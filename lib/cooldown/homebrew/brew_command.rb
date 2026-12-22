# typed: true
# frozen_string_literal: true

require "abstract_command"
require "tap"
require "trust"
require_relative "../arguments"

module Homebrew
  module Cooldown
    # The arguments of `brew install`, `brew reinstall` or `brew upgrade`, read by Homebrew's own parser.
    class BrewCommand
      attr_reader :args

      # `outdated` shows what `upgrade` would do, so it takes the same options. `stats` and `config` only
      # use it to find packages.
      def initialize(action, argv)
        action = "upgrade" if %w[outdated stats config].include?(action)
        require "cmd/#{action}"
        @argv = argv
        @parser = AbstractCommand.command(action).parser
        @args = @parser.parse(argv)
        validate(action)
      end

      def names = args.named.to_a

      def dry_run? = args.respond_to?(:dry_run?) && args.dry_run?

      def options
        # Homebrew leaves switched off options such as `--no-binaries` out of its list.
        negated = @argv.take_while { |argument| argument != "--" }.grep(/\A--no-/)
        # Options set by environment variables also apply to the `brew` command that is run.
        environment = args.instance_variable_get(:@env_options).map { |name| @parser.name_to_option(name) }
        given = (args.options_only | negated) - ["--dry-run", *environment]
        Arguments.by_kind(given, @parser.conflicts)
      end

      # Adds missing taps of names such as `user/tap/formula` and trusts these packages.
      def prepare_taps(action)
        names.each { |name| Tap.with_formula_name(name)&.first&.ensure_installed! } if action == "install"
        Trust.trust_fully_qualified_items!(names, type: args.only_formula_or_cask, ask: !args.no_ask?)
      end

      private

      # `brew upgrade` checks these when it runs, but by then it is always called with names.
      def validate(action)
        return if action != "upgrade"
        raise UsageError, "`--build-from-source` requires at least one formula." if
          args.build_from_source? && names.empty?
        raise UsageError, "`--minimum-version` requires exactly one formula or cask argument." if
          args.minimum_version.present? && names.length != 1
      end
    end
  end
end
