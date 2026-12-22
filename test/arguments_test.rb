# typed: true
# frozen_string_literal: true

require_relative "support"
require_relative "../lib/cooldown/arguments"

test "options of `brew cooldown` are separated from those of `brew`" do
  own, others = Homebrew::Cooldown::Arguments.split(
    %w[install --hours 24 --HEAD --exclude=a --cc gcc-9 jq --ignore-cooldown b -s --json -n],
  )
  assert_equal %w[install --hours 24 --exclude=a --ignore-cooldown b --json -n], own
  assert_equal %w[--HEAD --cc gcc-9 jq -s], others
end

test "global options go to both and nothing after `--` is an option" do
  own, others = Homebrew::Cooldown::Arguments.split(%w[-v upgrade --greedy -- --json])
  assert_equal %w[-v upgrade], own
  assert_equal %w[-v --greedy -- --json], others
end

test "options are kept for the kinds that Homebrew accepts them for" do
  conflicts = [%w[cask HEAD], %w[formula appdir], %w[formula binaries], %w[cask with_x], %w[formula cask],
               %w[ask no_ask]]
  options = %w[--force --HEAD --with-x --appdir=/a=b --no-binaries --no-ask --cask]
  assert_equal({ formula: %w[--force --HEAD --with-x --no-ask],
                 cask:    %w[--force --appdir=/a=b --no-binaries --no-ask] },
               Homebrew::Cooldown::Arguments.by_kind(options, conflicts))
end
