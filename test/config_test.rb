# typed: true
# frozen_string_literal: true

require_relative "support"
require_relative "../lib/cooldown/config_file"
require_relative "../lib/cooldown/config_report"

CONFIG = <<~YAML
  # My rules
  default: 3d # careful

  formulae:
      # released daily
      mise: 12h   # fast
      "openssl@3": 1d
  casks:
      mise: 0h
YAML

def with_config(content)
  Dir.mktmpdir do |directory|
    path = "#{directory}/new/cooldown.yml"
    file = Homebrew::Cooldown::ConfigFile.new(path)
    file.write(content) if content
    yield file
  end
end

def assert_config_error(content, part)
  with_config(content) do |file|
    file.read
  rescue Homebrew::Cooldown::ConfigFile::Error => e
    assert_includes e.message, part
  else
    raise TestSupport::Failure, "expected an error for #{content.inspect}"
  end
end

def rules(...) = Homebrew::Cooldown::Rules.new(...)

test "the config file is read, with days as hours and separate formulae and casks" do
  with_config(CONFIG) do |file|
    assert_equal({ default: 72, formula: { "mise" => 12, "openssl@3" => 24 }, cask: { "mise" => 0 } }, file.read)
  end
  [nil, "", "# nothing\n", "formulae:\ncasks: {}\n"].each do |content|
    with_config(content) { |file| assert_equal({ default: nil, formula: {}, cask: {} }, file.read) }
  end
end

test "an unclear config file is an error with the line" do
  assert_config_error "default: 12\n", "cooldown.yml:1: default: a time must look like 12h or 2d"
  assert_config_error "formulae:\n  a: 1h\n  a: 2h\n", ":3: a is given twice"
  assert_config_error "formulas:\n  a: 1h\n", ":1: unknown key \"formulas\""
  assert_config_error "formulae:\n  a:\n", ":2: a: a time"
  assert_config_error "formulae:\n  - a\n", "must contain"
  assert_config_error "formulae:\n  a: 1.5h\n", "a time must look like"
  assert_config_error "formulae: [\n", "cooldown.yml:"
  assert_config_error "just text\n", "must contain"
end

test "changing a rule keeps comments and all other lines" do
  with_config(CONFIG) do |file|
    assert_equal CONFIG.sub("mise: 12h ", "mise: 6h "), file.with(:formula, "mise", "6h")
    assert_equal CONFIG.sub("mise: 0h", "mise: 2d"), file.with(:cask, "mise", "2d")
    assert_equal CONFIG.sub("3d", "48h"), file.with(nil, "default", "48h")
    assert_equal CONFIG.sub("    mise: 0h\n", "    codex: 1d\n    mise: 0h\n"), file.with(:cask, "codex", "1d")
    assert_equal CONFIG.sub(/^ +"openssl.*\n/, ""), file.without(:formula, "openssl@3")
    assert_equal CONFIG.sub(/^default.*\n/, ""), file.without(nil, "default")
  end
end

test "rules can be added to a file that does not exist" do
  with_config(nil) do |file|
    [[:cask, "codex", "1d"], [:formula, "user/tap/foo", "0h"], [nil, "default", "72h"]].each do |rule|
      file.write(file.with(*rule))
    end
    assert_equal({ default: 72, formula: { "user/tap/foo" => 0 }, cask: { "codex" => 24 } }, file.read)
    assert_includes File.read(file.path), "# Rules of `brew cooldown`"
  end
end

test "a file in another YAML style is not changed" do
  with_config("formulae: {mise: 12h}\n") do |file|
    assert_equal({ "mise" => 12 }, file.read[:formula])
    file.with(:formula, "jq", "1h")
  rescue Homebrew::Cooldown::ConfigFile::Error => e
    assert_includes e.message, "edit it by hand"
  else
    raise TestSupport::Failure, "expected an error"
  end
end

test "the most specific cooldown applies" do
  foo = package
  assert_equal 48, rules.hours(foo)
  assert_equal 72, rules(default: 72).hours(foo)
  assert_equal 24, rules(default: 72, environment: 24).hours(foo)
  assert_equal 12, rules(default: 72, environment: 24, formulae: { "foo" => 12 }).hours(foo)
  assert_equal 96, rules(option: 96, environment: 24, formulae: { "foo" => 12 }).hours(foo)
  assert_equal 48, rules(casks: { "foo" => 12 }).hours(foo)
  assert_equal 48, rules(formulae: { "foo" => 12 }).hours(package("user/tap/foo"))
end

test "a rule applies to its package only, also as a dependency" do
  ages = { "foo" => 13, "bar" => 13 }
  own = rules(formulae: { "foo" => 12 })
  assert_equal 1, run_app("upgrade", [package], ages:, rules: own)[:commands].length
  held = run_app("upgrade", [package(dependencies: [package("bar")])], ages:, rules: own)
  assert_equal [], held[:commands]
  assert_includes held[:out], "dependency bar 2.0: available in 1d 11h"
  both = rules(formulae: { "foo" => 12, "bar" => 13 })
  allowed = run_app("upgrade", [package(dependencies: [package("bar")])], ages:, rules: both)
  assert_equal 1, allowed[:commands].length
  assert_includes allowed[:out], "older than 12h"
end

test "a longer rule holds a package that is older than the default" do
  longer = rules(formulae: { "foo" => 72 })
  assert_equal [], run_app("upgrade", [package], ages: { "foo" => 60 }, rules: longer)[:commands]
end

test "an unknown age holds a package even without a cooldown" do
  ages = { "foo" => Homebrew::Cooldown::Unknown.new("no luck") }
  assert_equal [], run_app("upgrade", [package], ages:, rules: rules(formulae: { "foo" => 0 }))[:commands]
end

test "the config report shows every rule, where the default comes from and unused rules" do
  with_config(CONFIG) do |file|
    all = rules(environment: 24, default: 72, formulae: { "mise" => 12 }, casks: { "gone" => 0 })
    report = Homebrew::Cooldown::ConfigReport.new(all, file:, installed: { formula: ["mise"], cask: [] })
    assert_includes report.text, "Default cooldown: 24h (HOMEBREW_COOLDOWN_HOURS)"
    assert report.text.match?(/^mise +formula +12h +yes$/)
    assert report.text.match?(/^gone +cask +0h +no$/)
    assert_equal 2, JSON.parse(report.json).fetch("packages").length
  end
end
