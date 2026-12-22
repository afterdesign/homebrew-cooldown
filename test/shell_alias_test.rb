# typed: true
# frozen_string_literal: true

require_relative "support"
require_relative "../lib/cooldown/shell_alias"

def with_profile(content)
  Dir.mktmpdir do |directory|
    target = "#{directory}/dotfiles-zshrc"
    File.write(target, content) if content
    File.symlink(target, "#{directory}/.zshrc")
    script = "/tap/shell/brew-cooldown.sh"
    yield Homebrew::Cooldown::ShellAlias.new(profile: "#{directory}/.zshrc", script:), target
  end
end

test "the alias is added on its own line and removed without a trace" do
  with_profile("export A=1") do |shell_alias, target|
    assert !shell_alias.added?
    shell_alias.add
    assert shell_alias.added?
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
  with_profile("source \"$(brew --repository)/x/shell/brew-cooldown.sh\"\n") { |item, _| assert item.added? }
  with_profile("# source /x/shell/brew-cooldown.sh\n") { |item, _| assert !item.added? }
end
