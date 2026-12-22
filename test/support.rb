# typed: true
# frozen_string_literal: true

require "digest"
require "stringio"
require "tmpdir"
require_relative "../lib/cooldown/app"

# Homebrew's Ruby ships without a test framework, so this is the small part of one that is needed.
module TestSupport
  include Homebrew::Cooldown

  NOW = Time.utc(2026, 12, 22, 12).freeze
  HOUR = 3600

  class Failure < StandardError
  end

  @tests = []

  class << self
    attr_reader :tests

    def run
      failures = tests.count do |name, block|
        Object.new.extend(TestSupport).instance_eval(&block)
        puts "ok    #{name}"
        false
      rescue => e
        puts "FAIL  #{name}", "#{e.class}: #{e.message}", e.backtrace.first(4)
        true
      end
      puts "#{tests.length} tests, #{failures} failures"
      exit 1 if failures.positive?
    end
  end

  def assert(condition, message = "expected a true value")
    raise Failure, message unless condition
  end

  def assert_equal(expected, actual)
    assert(expected == actual, "expected #{expected.inspect}, got #{actual.inspect}")
  end

  def assert_includes(text, part)
    assert(text.include?(part), "expected #{text.inspect} to include #{part.inspect}")
  end

  def assert_unknown(part)
    yield
  rescue Unknown => e
    assert_includes(e.message, part)
  else
    raise Failure, "expected the age to be unknown"
  end

  def formula_source(version: "1.0", extra: "", bottle: "aaa")
    <<~RUBY
      class Foo < Formula
        desc "Foo"
        url "https://example.com/foo-#{version}.tar.gz"
        sha256 "#{Digest::SHA256.hexdigest(version)}"
      #{extra}
        bottle do
          sha256 cellar: :any, arm64_tahoe: "#{bottle}"
        end
      end
    RUBY
  end

  def package(name = "foo", kind: :formula, installed: ["1.0"], version: "2.0", **options)
    tap_name = "homebrew/core"
    tap_name = "homebrew/cask" if kind == :cask
    Package.new(kind:, name:, installed:, version:, tap_name:, path: "#{name}.rb",
                checksum: Digest::SHA256.hexdigest(formula_source(version:)), **options)
  end

  # Runs the app with a fake GitHub. `ages` maps names to hours since the merge, or to an Unknown.
  def run_app(action, packages, ages:, names: [], cves: nil, client: nil, **options)
    client ||= FakeGitHub.new(ages)
    commands = []
    out = StringIO.new
    err = StringIO.new
    planner = Object.new
    planner.define_singleton_method(:plan) { |_action, _names| packages }
    success = Dir.mktmpdir do |directory|
      ages = Ages.new(cache: Cache.new("#{directory}/ages.json"), github: GitHubHistory.new(client),
                      taps: TapHistory.new(client, nil))
      brew = lambda do |environment, arguments|
        commands << [environment, arguments]
        true
      end
      App.new(planner:, ages:, cves:, brew:, out:, err:, now: NOW, rules: Rules.new, **options).run(action, names)
    end
    { success:, commands:, out: out.string, err: err.string }
  end

  # Answers GraphQL queries like GitHub, with one merged pull request per package.
  class FakeGitHub
    def initialize(ages)
      @ages = ages
    end

    def authenticated? = true

    def graphql(query)
      query.scan(/^p(\d+): .*?history\(path: "([^"]+)"/m).to_h do |index, path|
        hours = @ages.fetch(path.delete_suffix(".rb"))
        raise hours if hours.is_a?(Exception)

        merged = (NOW - (hours * HOUR)).iso8601
        ["p#{index}", { "object" => { "history" => { "pageInfo" => { "hasNextPage" => false }, "nodes" => [
          node(TestSupport.source("2.0"), merged),
          node(TestSupport.source("1.0"), (NOW - (9000 * HOUR)).iso8601),
        ] } } }]
      end
    end

    private

    def node(text, merged)
      { "oid" => text.hash.to_s, "file" => { "object" => { "text" => text, "isTruncated" => false } },
        "associatedPullRequests" => { "nodes" => [{ "mergedAt" => merged, "baseRefName" => "main" }] } }
    end
  end

  def self.source(version) = Object.new.extend(TestSupport).formula_source(version:)
end

NOW = TestSupport::NOW
HOUR = TestSupport::HOUR

def test(name, &block) = TestSupport.tests << [name, block]
