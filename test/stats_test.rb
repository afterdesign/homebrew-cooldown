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

test "missed updates are the versions replaced before the cooldown was over" do
  # Replaced after 1, 2 and 1.5 days. The last one is still waiting, and the first is before the period.
  mixed = frequency(20, 5.5, 4.5, 2.5, 1)
  assert_equal [4, 2], [mixed.releases, mixed.missed(48)]
  assert_equal [0, 0, 1, 3], [mixed.missed(0), mixed.missed(24), mixed.missed(25), mixed.missed(49)]
end

test "gaps are the times between versions of the period" do
  assert_equal [1 * DAY, 2 * DAY], frequency(20, 9, 8, 6, 0).gaps
  assert_equal [1 * DAY, 1.5 * DAY], frequency(20, 9, 8, 6).gaps
  assert_equal [], frequency(20, 6).gaps
  assert_equal [], frequency(20).gaps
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
  starts = Homebrew::Cooldown::ReleaseHistory.new(client, nil).load([foo], from: NOW - (30 * DAY))
  assert_equal [NOW - (90 * DAY), NOW - (3 * DAY)], starts.fetch(foo)
  assert_equal 2, client.queries.length
  Homebrew::Cooldown::ReleaseHistory.new(client, nil).load([foo], from: NOW - (2 * DAY))
  assert_equal 3, client.queries.length
end

test "the release history of other taps comes from their clones" do
  source = ->(version, bottle) { Object.new.extend(TestSupport).formula_source(version:, bottle:) }
  files = { "d" => source.call("2.0", "bbb"), "c" => source.call("2.0", "aaa"), "b" => source.call("1.0", "aaa") }
  clone = Object.new
  clone.define_singleton_method(:dated_log) do |_|
    { "d" => 1, "c" => 3, "b" => 90, "a" => 95 }.map { |sha, age| [sha, (NOW - (age * DAY)).iso8601] }
  end
  # Fails for "a", which is not needed.
  clone.define_singleton_method(:show) { |sha, _| files.fetch(sha) }
  git = Object.new
  git.define_singleton_method(:clone) { |name| clone if name == "user/tap" }
  foo = package("user/tap/foo")
  foo.tap_name = "user/tap"
  gone = package("gone/tap/foo")
  gone.tap_name = "gone/tap"
  starts = Homebrew::Cooldown::ReleaseHistory.new(nil, git).load([foo, gone], from: NOW - (30 * DAY))
  assert_equal [NOW - (90 * DAY), NOW - (3 * DAY)], starts.fetch(foo)
  assert_equal "tap is not cloned locally", starts.fetch(gone).message
end

test "an API error is not a release history" do
  client = Object.new
  client.define_singleton_method(:graphql) { |_| raise Homebrew::Cooldown::Unknown, "limit" }
  starts = Homebrew::Cooldown::ReleaseHistory.new(client, nil).load([package], from: NOW)
  assert_equal ["limit"], starts.values.map(&:message)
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
  assert text.match?(/^daily +formula +1d 0h +1d 0h +48h +10 of 11 +12d 0h\napp /)
  assert_includes text, "daily got 11 new versions, typically 1d 0h apart"
  assert_includes text, "brew cooldown config set --formula daily 12h"
  assert_equal false, text.include?("--cask app")
  assert !text.match?(/^rare/)
  assert_includes text, "Not checked (limit): odd"
  all = Homebrew::Cooldown::Stats.new(starts, **options, all: true).text
  assert all.match?(/^rare +formula +- +- +48h +0 of 0/)
  data = JSON.parse(Homebrew::Cooldown::Stats.new(starts, **options).json).fetch("packages")
  suggested = data.to_h { |item| item.values_at("name", "suggested_hours") }
  assert_equal({ "daily" => 12, "app" => nil, "rare" => nil, "odd" => nil }, suggested)
end

test "statistics compare the rules with another cooldown" do
  daily = 12.downto(0).map { |age| NOW - (age * DAY) }
  starts = { package("daily") => daily, package("rare") => [NOW - (50 * DAY)] }
  options = { rules: Homebrew::Cooldown::Rules.new, days: 10, now: NOW }
  text = Homebrew::Cooldown::Stats.new(starts, **options, trial: 12).text
  assert text.match?(/^daily +formula +1d 0h +1d 0h +48h -> 12h +10 -> 0 of 11 +12d 0h -> 12h 0m$/)
  assert_includes text, "1 of 2 packages"
  assert_includes text, "for all packages, it would be 0."
  assert_includes text, "With 12h, it would be 0 of 11"
  assert_includes text, "brew cooldown config set --formula daily 12h"
  longer = Homebrew::Cooldown::Stats.new(starts, **options, trial: 72).text
  assert_equal false, longer.include?("config set")
  item = JSON.parse(Homebrew::Cooldown::Stats.new(starts, **options, trial: 12).json).fetch("packages").first
  assert_equal [48, 10], item.values_at("cooldown_hours", "missed_updates")
  assert_equal [12, 0], item["trial"].values_at("cooldown_hours", "missed_updates")
end
