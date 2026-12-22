# typed: true
# frozen_string_literal: true

require_relative "support"

RangeStatus = Struct.new(:fixed, :fixed_in) do
  def fixed? = fixed
end

FakeVulnerability = Struct.new(:id, :listed, :range, :commits, keyword_init: true) do
  def identifiers = [id]

  def cve_ids = identifiers.grep(/\ACVE-/)

  def lists_version?(*versions) = versions.intersect?(listed || [])

  def affected = []

  def range_status_for_entries(_entries, _version) = range

  def git_fix_commits(_url) = commits || []
end

def assess(vulnerability, resolved: [], recipe: nil, included: [])
  target = Homebrew::Cooldown::FixTarget.new(version: "2.0", tag: "v2.0", repo_url: "https://github.com/a/b",
                                             resolved_ids: resolved)
  inclusion = Object.new
  inclusion.define_singleton_method(:included_in_ref) do |_repository, sha, ref:|
    "release" if ref == "refs/tags/v2.0" && included.include?(sha)
  end
  result = Homebrew::Cooldown::Cves.assess([vulnerability], target:, installed_recipe: recipe, inclusion:)
  [result.fixed, result.remaining]
end

test "a CVE is fixed if the release contains the fix" do
  vulnerability = FakeVulnerability.new(id: "CVE-1", commits: [["x", "y"]])
  assert_equal [["CVE-1"], []], assess(vulnerability, included: ["y"])
  assert_equal [[], ["CVE-1"]], assess(vulnerability)
end

test "every affected range needs a fix" do
  assert_equal [[], ["CVE-1"]], assess(FakeVulnerability.new(id: "CVE-1", commits: [["x"], ["y"]]), included: ["x"])
end

test "a CVE is fixed past a published fixed version, but not past `last_affected`" do
  assert_equal [["CVE-1"], []], assess(FakeVulnerability.new(id: "CVE-1", range: RangeStatus.new(true, "1.5")))
  assert_equal [[], ["CVE-1"]], assess(FakeVulnerability.new(id: "CVE-1", range: RangeStatus.new(true, nil)))
end

test "no information about the new version is not a fix" do
  assert_equal [[], ["CVE-1"]], assess(FakeVulnerability.new(id: "CVE-1"))
end

test "a version listed as affected is not fixed" do
  vulnerability = FakeVulnerability.new(id: "CVE-1", listed: ["v2.0"], commits: [["x"]])
  assert_equal [[], ["CVE-1"]], assess(vulnerability, included: ["x"])
end

test "a Homebrew patch fixes a CVE, unless the installed version already had it" do
  vulnerability = FakeVulnerability.new(id: "CVE-1")
  assert_equal [["CVE-1"], []], assess(vulnerability, resolved: ["CVE-1"])
  assert_equal [[], []], assess(vulnerability, resolved: ["CVE-1"], recipe: 'resolves "CVE-1"')
end

test "advisories without a CVE do not count" do
  assert_equal [[], []], assess(FakeVulnerability.new(id: "OSV-1", commits: [["x"]]), included: ["x"])
end
