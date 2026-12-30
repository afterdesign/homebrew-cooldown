# typed: true
# frozen_string_literal: true

require_relative "support"

FIXED = Homebrew::Cooldown::CveResult.new(fixed: ["CVE-2026-1"], remaining: ["CVE-2026-2"]).freeze
UNFIXED = Homebrew::Cooldown::CveResult.new(fixed: [], remaining: ["CVE-2026-1"]).freeze

test "a version is allowed at exactly 48 hours" do
  result = run_app("upgrade", [package], ages: { "foo" => 48 })
  assert_equal [[{}, ["upgrade", "--formula", "foo"]]], result[:commands]
end

test "a version is held one second before 48 hours" do
  result = run_app("upgrade", [package], ages: { "foo" => 48 - (1.0 / 3600) })
  assert_equal [], result[:commands]
  assert_includes result[:out], "available in 1m"
end

test "a held version shows how long is left" do
  result = run_app("outdated", [package], ages: { "foo" => 5 })
  assert_includes result[:out], "available in 1d 19h"
  assert result[:success]
end

test "a fresh dependency holds the package" do
  item = package(dependencies: [package("bar", installed: [])])
  result = run_app("upgrade", [item], ages: { "foo" => 100, "bar" => 2 })
  assert_equal [], result[:commands]
  assert_includes result[:out], "dependency bar 2.0: available in 1d 22h"
end

test "the table names three blockers and JSON names all" do
  names = %w[a b c d e]
  item = package(dependencies: names.map { |name| package(name, installed: []) })
  ages = { "foo" => 100, **names.to_h { |name| [name, 1] } }
  assert_includes run_app("outdated", [item], ages:)[:out], "; and 2 more"
  data = JSON.parse(run_app("outdated", [item], ages:, json: true)[:out])
  assert_equal names, data.dig("packages", 0, "blockers").map { |blocker| blocker["name"] }
end

test "a fresh dependent holds the package, as Homebrew would upgrade it too" do
  item = package(dependents: [package("app")])
  result = run_app("upgrade", [item], ages: { "foo" => 100, "app" => 2 })
  assert_equal [], result[:commands]
  assert_includes result[:out], "dependent app 2.0"
end

test "an unknown age holds the package and gives the reason" do
  result = run_app("upgrade", [package], ages: { "foo" => Homebrew::Cooldown::Unknown.new("no luck") })
  assert_equal [], result[:commands]
  assert_includes result[:out], "age unknown: no luck"
end

test "a rate limit holds every package" do
  limit = Homebrew::Cooldown::Unknown.new("GitHub rate limit exceeded until 14:05")
  result = run_app("upgrade", [package, package("bar")], ages: { "foo" => limit, "bar" => limit })
  assert_equal [], result[:commands]
  assert_equal 2, result[:out].scan("rate limit exceeded until 14:05").length
end

test "a plan that cannot be computed is held, even with --ignore-cooldown" do
  result = run_app("upgrade", [package(error: "no plan")], ages: {}, ignored: ["foo"])
  assert_equal [], result[:commands]
  assert_includes result[:out], "no plan"
end

test "a fixed CVE skips the cooldown, with only the needed dependencies" do
  item = package(dependencies: [package("bar"), package("old")], dependents: [package("app")])
  cves = { "foo" => FIXED, "other" => UNFIXED }
  ages = { "foo" => 1, "bar" => 1, "old" => 100, "app" => 1, "other" => 1 }
  result = run_app("upgrade", [item, package("other")], cves: ->(pkg) { cves.fetch(pkg.name) }, ages:)
  assert_equal [[{ "HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK" => "1" }, ["upgrade", "--formula", "foo"]]],
               result[:commands]
  assert_includes result[:out], "fixes CVE-2026-1"
  assert_includes result[:out], "also installs dependencies in cooldown: bar 2.0\n"
  assert_includes result[:out], "CVEs without a proven fix: CVE-2026-2"
  assert_includes result[:out], "stay outdated"
end

test "a CVE without a proven fix does not skip the cooldown" do
  result = run_app("upgrade", [package], ages: { "foo" => 1 }, cves: ->(_) { UNFIXED })
  assert_equal [], result[:commands]
  assert_includes result[:out], "CVEs without a proven fix: CVE-2026-1"
end

test "a new installation has no CVE exception and points to --ignore-cooldown" do
  result = run_app("install", [package(installed: [])], names: ["foo"], ages: { "foo" => 1 },
                   cves: ->(_) { raise "must not be asked" })
  assert_equal [], result[:commands]
  assert_equal false, result[:success]
  assert_includes result[:err], "brew cooldown install --ignore-cooldown=foo foo"
end

test "a cask has no CVE exception" do
  item = package(kind: :cask)
  cask = run_app("upgrade", [item], ages: { "foo" => 1 }, cves: ->(_) { raise "must not be asked" })
  assert_equal [], cask[:commands]
end

test "`version :latest` has no age" do
  result = run_app("upgrade", [package(kind: :cask, latest: true)], ages: {})
  assert_equal [], result[:commands]
  assert_includes result[:out], "cannot be dated"
end

test "--ignore-cooldown covers only the named packages" do
  item = package(dependencies: [package("bar")])
  ages = { "foo" => 1, "bar" => 1 }
  assert_equal [], run_app("install", [item], names: ["foo"], ages:, ignored: ["foo"])[:commands]
  assert_equal 1, run_app("install", [item], names: ["foo"], ages:, ignored: ["foo", "bar"])[:commands].length
end

test "--exclude leaves a package out, also as a dependency or dependent" do
  ages = { "foo" => 100, "bar" => 100 }
  assert_equal [], run_app("upgrade", [package], ages:, excluded: ["foo"])[:commands]
  assert_equal [], run_app("upgrade", [package(dependencies: [package("bar")])], ages:, excluded: ["bar"])[:commands]
  dependent = run_app("upgrade", [package(dependents: [package("bar")])], ages:, excluded: ["bar"])
  assert_equal "1", dependent[:commands].first.first["HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK"]
end

test "formulae and casks are upgraded by name, and never without names" do
  items = [package, package("app", kind: :cask), package("young")]
  result = run_app("upgrade", items, ages: { "foo" => 100, "app" => 100, "young" => 1 })
  assert_equal [["upgrade", "--formula", "foo"], ["upgrade", "--cask", "app"]], result[:commands].map(&:last)
  assert_equal [], run_app("upgrade", [], ages: {})[:commands]
end

test "--dry-run runs nothing" do
  result = run_app("upgrade", [package], ages: { "foo" => 100 }, dry_run: true)
  assert_equal [], result[:commands]
  assert_includes result[:out], "Would run: brew upgrade --formula foo"
end

test "--json prints only JSON" do
  data = JSON.parse(run_app("upgrade", [package], ages: { "foo" => 5 }, json: true, dry_run: true)[:out])
  item = data.fetch("packages").first
  assert_equal ["hold", 5.0, "2026-12-24T07:00:00Z"], item.values_at("decision", "age_hours", "available_at")
end

test "options are passed to `brew` for the kinds of packages they apply to" do
  options = { formula: ["--force", "--HEAD"], cask: ["--force"] }
  items = [package, package("app", kind: :cask), package("young")]
  result = run_app("install", items, ages: { "foo" => 100, "app" => 100, "young" => 1 }, options:,
                                     names: ["foo", "app", "young"])
  assert_equal [["install", "--formula", "--force", "--HEAD", "foo"], ["install", "--cask", "--force", "app"]],
               result[:commands].map(&:last)
  assert_includes result[:err], "install --ignore-cooldown=young --force --HEAD foo app young"
end

test "HEAD has no age and no CVE exception" do
  result = run_app("upgrade", [package(latest: true)], ages: {}, cves: ->(_) { raise "must not be asked" })
  assert_equal [], result[:commands]
  assert_includes result[:out], "HEAD cannot be dated"
end

test "colours do not change the text or the alignment" do
  items = [package, package("longer-name")]
  ages = { "foo" => 100, "longer-name" => 1 }
  style = Homebrew::Cooldown::Style.new(enabled: true)
  plain = run_app("upgrade", items, names: ["foo"], ages:, dry_run: true)
  coloured = run_app("upgrade", items, names: ["foo"], ages:, dry_run: true, out_style: style, err_style: style)
  assert_equal false, plain[:out].include?("\e")
  assert_includes coloured[:out], "\e[1mbrew upgrade --formula foo\e[0m"
  assert_includes coloured[:err], "  \e[1mbrew cooldown upgrade --ignore-cooldown=longer-name foo\e[0m"
  assert_equal plain.values_at(:out, :err), coloured.values_at(:out, :err).map { |text| text.gsub(/\e\[\d+m/, "") }
end

test "a terminal shows how much of the cooldown has passed" do
  items = [package, package("half"), package("almost"), package("old"), package("odd")]
  ages = { "foo" => 0, "half" => 24, "almost" => 47.9, "old" => 48, "odd" => Homebrew::Cooldown::Unknown.new("no luck") }
  lines = run_app("outdated", items, ages:, out_width: 80)[:out].lines
  bars = ["░" * 10, "#{"█" * 5}#{"░" * 5}", "#{"█" * 9}░", "█" * 10]
  assert_equal bars, lines[1..4].map { |line| line[/[█░]+/] }
  assert_equal nil, lines[5][/[█░]/]
  assert_equal 1, lines.map { |line| line.index(/Decision|hold|ok/) }.uniq.length
end

test "a bar uses the cooldown of its own package" do
  rules = Homebrew::Cooldown::Rules.new(formulae: { "foo" => 12 })
  assert_includes run_app("outdated", [package], ages: { "foo" => 6 }, rules:, out_width: 80)[:out], " █████░░░░░  6h"
end

test "bars are left out of files, JSON and terminals that are too narrow" do
  ages = { "foo" => 5 }
  plain = run_app("outdated", [package], ages:)[:out]
  width = plain.lines.map { |line| line.chomp.length }.max
  assert_equal false, plain.match?(/[█░]/)
  assert_equal plain, run_app("outdated", [package], ages:, out_width: width + 11)[:out]
  assert_includes run_app("outdated", [package], ages:, out_width: width + 12)[:out], "█"
  assert_equal false, run_app("outdated", [package], ages:, json: true, out_width: 80)[:out].match?(/[█░]/)
end

test "a long reason does not remove the bars" do
  item = package(dependencies: [package("bar", installed: [])])
  out = run_app("outdated", [item], ages: { "foo" => 5, "bar" => 2 }, out_width: 80)[:out]
  assert out.lines[1].length > 80
  assert_includes out, "█"
end

test "a pinned package is listed but not upgraded" do
  result = run_app("outdated", [package(pinned: "1.0")], ages: { "foo" => 100 })
  assert_includes result[:out], "skip      pinned at 1.0"
end

test "`outdated` fails if a named package is outdated, like `brew outdated`" do
  ages = { "foo" => 100 }
  assert_equal false, run_app("outdated", [package], names: ["foo"], ages:)[:success]
  assert_equal true, run_app("outdated", [], names: ["foo"], ages:)[:success]
  assert_equal true, run_app("outdated", [package], ages:)[:success]
end
