# typed: true
# frozen_string_literal: true

require_relative "support"

def entry(source, hours_ago)
  time = hours_ago && (TestSupport::NOW - (hours_ago * TestSupport::HOUR))
  Homebrew::Cooldown::Entry.new(sha: "x", source:, published_at: time)
end

def publication(entries, complete: true, kind: :formula)
  Homebrew::Cooldown::History.new(entries:, complete:)
                             .publication(kind:, checksum: Digest::SHA256.hexdigest(entries.first.source))
end

test "bottle rebuilds and cosmetic changes keep the age" do
  result = publication([
    entry(formula_source(version: "2.0", bottle: "ccc", extra: "  livecheck do\n    url :stable\n  end"), 1),
    entry(formula_source(version: "2.0", bottle: "bbb"), 5),
    entry(formula_source(version: "2.0"), 100),
    entry(formula_source(version: "1.0"), 900),
  ])
  assert_equal NOW - (100 * HOUR), result.time
  assert_equal false, result.at_least
end

test "a revision bump restarts the age" do
  result = publication([
    entry(formula_source(version: "2.0", extra: "  revision 1"), 3),
    entry(formula_source(version: "2.0"), 100),
  ])
  assert_equal NOW - (3 * HOUR), result.time
end

test "a new checksum for the same version restarts the age" do
  cask = lambda do |sha|
    <<~RUBY
      cask "foo" do
        version "2.0"
        sha256 arm:   "a",
               intel: "#{sha}"

        zap trash: "x"
      end
    RUBY
  end
  result = publication([entry(cask.call("new"), 3), entry(cask.call("old"), 100)], kind: :cask)
  assert_equal NOW - (3 * HOUR), result.time
end

test "a new inline patch restarts the age" do
  result = publication([entry("#{formula_source}__END__\n+new", 3), entry("#{formula_source}__END__\n+old", 100)])
  assert_equal NOW - (3 * HOUR), result.time
end

test "a definition missing from the history has no age" do
  history = Homebrew::Cooldown::History.new(entries: [entry(formula_source, 100)], complete: true)
  assert_unknown("not found") { history.publication(kind: :formula, checksum: "other") }
end

test "a version without any merged pull request has no age" do
  assert_unknown("no publication time") { publication([entry(formula_source, nil)]) }
end

test "a version commit without a pull request uses the next later one" do
  result = publication([
    entry(formula_source(version: "2.0", bottle: "bbb"), 10),
    entry(formula_source(version: "2.0"), nil),
    entry(formula_source(version: "1.0"), 900),
  ])
  assert_equal NOW - (10 * HOUR), result.time
  assert result.at_least
end

test "an incomplete history gives a minimum age" do
  assert publication([entry(formula_source, 100)], complete: false).at_least
end

test "GraphQL uses the merge into the main branch, not the commit" do
  client = Object.new
  client.define_singleton_method(:authenticated?) { true }
  client.define_singleton_method(:graphql) do |_query|
    { "p0" => { "object" => { "history" => { "pageInfo" => { "hasNextPage" => false }, "nodes" => [{
      "oid" => "a", "committedDate" => "2026-01-01T00:00:00Z",
      "file" => { "object" => { "text" => TestSupport.source("2.0"), "isTruncated" => false } },
      "associatedPullRequests" => { "nodes" => [
        { "mergedAt" => "2026-12-20T00:00:00Z", "baseRefName" => "feature" },
        { "mergedAt" => "2026-12-21T00:00:00Z", "baseRefName" => "main" },
        { "mergedAt" => nil, "baseRefName" => "main" },
      ] }
    }] } } } }
  end
  item = package
  history = Homebrew::Cooldown::GitHubHistory.new(client).load([item]).fetch(item)
  assert_equal Time.utc(2026, 12, 21), history.publication(kind: :formula, checksum: item.checksum).time
end

test "a package that GitHub cannot answer for does not affect the others" do
  good = Array.new(6) { |index| package("good#{index}") }
  slow = package("slow")
  ages = good.to_h { |item| [item.name, 60] }.merge("slow" => Homebrew::Cooldown::Unknown.new("timed out"))
  histories = Homebrew::Cooldown::GitHubHistory.new(TestSupport::FakeGitHub.new(ages)).load([slow, *good])
  assert_equal "timed out", histories.fetch(slow).message
  assert(good.all? { |item| histories.fetch(item).is_a?(Homebrew::Cooldown::History) })
end

test "without a token, REST is used and stops at the version change" do
  requests = []
  sources = { "c" => TestSupport.source("2.0"), "b" => TestSupport.source("1.0"), "a" => TestSupport.source("0.9") }
  client = Object.new
  client.define_singleton_method(:authenticated?) { false }
  client.define_singleton_method(:raw) do |_repository, sha, _path|
    requests << sha
    sources.fetch(sha)
  end
  client.define_singleton_method(:rest) do |path|
    requests << path
    next sources.keys.map { |sha| { "sha" => sha } } if path.include?("commits?")

    [{ "merged_at" => "2026-12-21T00:00:00Z", "base" => { "ref" => "main" } }]
  end
  item = package
  history = Homebrew::Cooldown::GitHubHistory.new(client).load([item]).fetch(item)
  assert_equal Time.utc(2026, 12, 21), history.publication(kind: :formula, checksum: item.checksum).time
  assert_equal ["c", "b"], requests.grep_v(/repos/)
  assert_equal 2, requests.grep(/repos/).length
end

test "other taps use the time of the first push that contains the commit" do
  clone = Object.new
  clone.define_singleton_method(:repository) { "me/homebrew-tap" }
  clone.define_singleton_method(:branch) { "main" }
  clone.define_singleton_method(:log) { |_path, _count| ["new"] }
  clone.define_singleton_method(:show) { |_sha, _path| TestSupport.source("2.0") }
  clone.define_singleton_method(:ancestor?) { |_sha, push| ["p3", "p2"].include?(push) }
  git = Object.new
  git.define_singleton_method(:clone) { |_name| clone }
  client = Object.new
  client.define_singleton_method(:rest) do |_path|
    [["p3", 22], ["p2", 21], ["p1", 20]].map do |after, day|
      { "after" => after, "timestamp" => "2026-12-#{day}T00:00:00Z" }
    end
  end
  item = package
  history = Homebrew::Cooldown::TapHistory.new(client, git).load([item]).fetch(item)
  assert_equal Time.utc(2026, 12, 21), history.publication(kind: :formula, checksum: item.checksum).time
end

test "the cache keeps ages but not failures" do
  Dir.mktmpdir do |directory|
    path = "#{directory}/sub/ages.json"
    calls = 0
    results = [Homebrew::Cooldown::Unknown.new("down"),
               Homebrew::Cooldown::History.new(entries: [entry(TestSupport.source("2.0"), 60)], complete: true)]
    github = Object.new
    github.define_singleton_method(:load) do |packages|
      calls += 1
      packages.to_h { |item| [item, results.fetch(calls - 1)] }
    end
    ages = Array.new(3) do
      Homebrew::Cooldown::Ages.new(cache: Homebrew::Cooldown::Cache.new(path), github:, taps: nil)
                              .load([package])[package]
    end
    assert ages[0].is_a?(Homebrew::Cooldown::Unknown)
    assert_equal NOW - (60 * HOUR), ages[1].time
    assert_equal ages[1], ages[2]
    assert_equal 2, calls
  end
end

test "a damaged cache is ignored" do
  Dir.mktmpdir do |directory|
    File.write("#{directory}/ages.json", "{broken")
    assert_equal nil, Homebrew::Cooldown::Cache.new("#{directory}/ages.json").fetch(package)
  end
end
