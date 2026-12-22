# typed: true
# frozen_string_literal: true

require_relative "support"
require_relative "../lib/cooldown/shell_alias"

def with_profile(content)
  Dir.mktmpdir do |directory|
    target = "#{directory}/dotfiles-zshrc"
    File.write(target, content) if content
    File.symlink(target, "#{directory}/.zshrc")
    script = "/Taps/me/homebrew-cooldown/shell/brew-cooldown.sh"
    yield Homebrew::Cooldown::ShellAlias.new(profile: "#{directory}/.zshrc", script:), target
  end
end

test "the alias is added on its own line and removed without a trace" do
  with_profile("export A=1") do |shell_alias, target|
    assert_equal :none, shell_alias.state
    shell_alias.add
    assert_equal :current, shell_alias.state
    assert_equal "export A=1\n#{shell_alias.line}\n", File.read(target)
    shell_alias.remove
    assert_equal "export A=1\n", File.read(target)
    assert File.symlink?(shell_alias.profile)
  end
end

test "the alias is added to a profile that does not exist yet" do
  with_profile(nil) do |shell_alias, target|
    shell_alias.add
    assert_equal "#{shell_alias.line}\n", File.read(target)
  end
end

test "a line added by hand counts, a commented one does not" do
  path = "Library/Taps/me/homebrew-cooldown/shell/brew-cooldown.sh"
  with_profile("source \"$(brew --repository)/#{path}\"\n") { |item, _| assert_equal :current, item.state }
  with_profile("# source /#{path}\n") { |item, _| assert_equal :none, item.state }
end

test "a line for another tap is replaced in the same place" do
  old = "[ -r \"/x\" ] && . \"/Taps/local/homebrew-cooldown/shell/brew-cooldown.sh\" # added\n"
  with_profile("first\n#{old}last") do |shell_alias, target|
    assert_equal :stale, shell_alias.state
    shell_alias.add
    assert_equal "first\n#{shell_alias.line}\nlast\n", File.read(target)
    assert_equal :current, shell_alias.state
  end
end

test "a missing script gives a warning and does not break the shell" do
  with_profile("") do |shell_alias, target|
    shell_alias.add
    ["bash", "zsh"].each do |shell|
      output = IO.popen([shell, "-c", ". '#{target}' && echo still-works", { err: [:child, :out] }], &:read)
      assert_includes output, "brew cooldown is not active"
      assert_includes output, "still-works"
    end
  end
end
