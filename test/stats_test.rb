# typed: true
# frozen_string_literal: true

require_relative "support"
require_relative "../lib/cooldown/release_history"
require_relative "../lib/cooldown/stats"

DAY = 24 * HOUR

# Versions that appeared this many days ago, seen over the last `days`.
def frequency(*ages, days: 10)
  Homebrew::Cooldown::Frequency.new(starts: ages.map { |age| NOW - (age * DAY) }, from: NOW - (days * DAY), now: NOW)
end

test "daily versions never get past the cooldown" do
  daily = frequency(*12.downto(0))
  assert_equal 11, daily.releases
  assert_equal 0.0, daily.available(48)
  assert_equal 12 * DAY, daily.longest_wait(48)
  assert daily.frequent?(48)
  assert !daily.frequent?(6)
  assert_equal 0.75, daily.available(6)
end

test "a single version waits exactly for the cooldown" do
  single = frequency(100, 5)
  assert_equal 1, single.releases
  assert_equal 0.8, single.available(48)
  assert_equal 2 * DAY, single.longest_wait(48)
  assert !single.frequent?(48)
end

test "a version that lasts exactly as long as the cooldown was available" do
  assert_equal 2 * DAY, frequency(4, 2).longest_wait(48)
  assert_equal 3 * DAY, frequency(4, 3, 0).longest_wait(48)
end

test "no cooldown means no wait" do
  assert_equal [1.0, 0], [frequency(20, 1).available(0), frequency(20, 1).longest_wait(0)]
end

# Two pages of commits: a new version, a rebuilt bottle, and an older version.
class FakeHistory
  attr_reader :queries

  def initialize
    @queries = []
  end

  def graphql(query)
    @queries << query
    second = query.include?('after: "next"')
    nodes = [node("2.0", 1, "bbb"), node("2.0", 3, "aaa")]
    nodes = [node("1.0", 90, "aaa")] if second
    { "repository" => { "object" => { "history" => {
      "pageInfo" => { "hasNextPage" => !second, "endCursor" => "next" }, "nodes" => nodes
    } } } }
  end

  def node(version, age, bottle)
    text = Object.new.extend(TestSupport).formula_source(version:, bottle:)
    { "committedDate" => (NOW - (age * DAY)).iso8601, "file" => { "object" => { "text" => text } } }
  end
end

test "the release history has versions, not rebuilt bottles, back to before the period" do
  client = FakeHistory.new
  foo = package
  starts = Homebrew::Cooldown::ReleaseHistory.new(client).load([foo], from: NOW - (30 * DAY))
  assert_equal [NOW - (90 * DAY), NOW - (3 * DAY)], starts.fetch(foo)
  assert_equal 2, client.queries.length
  Homebrew::Cooldown::ReleaseHistory.new(client).load([foo], from: NOW - (2 * DAY))
  assert_equal 3, client.queries.length
end

test "packages of other taps and API errors have no release history" do
  client = Object.new
  client.define_singleton_method(:graphql) { |_| raise Homebrew::Cooldown::Unknown, "limit" }
  other = package("other")
  other.tap_name = "user/tap"
  starts = Homebrew::Cooldown::ReleaseHistory.new(client).load([package, other], from: NOW)
  assert_equal ["limit", "not in homebrew/core or homebrew/cask"], starts.values.map(&:message).sort
end

test "statistics list frequent packages and suggest a shorter cooldown" do
  daily = 12.downto(0).map { |age| NOW - (age * DAY) }
  source = Struct.new(:auto_updates).new(true)
  starts = { package("daily") => daily, package("rare") => [NOW - (50 * DAY)],
             package("app", kind: :cask, source:) => daily,
             package("odd") => Homebrew::Cooldown::Unknown.new("limit") }
  options = { rules: Homebrew::Cooldown::Rules.new, days: 10, now: NOW }
  text = Homebrew::Cooldown::Stats.new(starts, **options).text
  assert_includes text, "2 of 3 packages"
  assert text.match?(/^daily +formula +11 +48h +0% +12d 0h$/)
  assert_includes text, "brew cooldown config set --formula daily 12h"
  assert_equal false, text.include?("--cask app")
  assert !text.match?(/^rare/)
  assert_includes text, "Not checked (limit): odd"
  assert Homebrew::Cooldown::Stats.new(starts, **options, all: true).text.match?(/^rare/)
  data = JSON.parse(Homebrew::Cooldown::Stats.new(starts, **options).json).fetch("packages")
  suggested = data.to_h { |item| item.values_at("name", "suggested_hours") }
  assert_equal({ "daily" => 12, "app" => nil, "rare" => nil, "odd" => nil }, suggested)
end
