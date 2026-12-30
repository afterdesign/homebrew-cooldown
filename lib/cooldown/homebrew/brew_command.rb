# typed: true
# frozen_string_literal: true

require "abstract_command"
require "tap"
require "trust"
require_relative "../arguments"

module Homebrew
  module Cooldown
    # The arguments of a `brew` command that `brew cooldown` stands in for, read by Homebrew's own parser.
    class BrewCommand
      attr_reader :args

      # `stats` and `config` only use the options of `upgrade` to find packages.
      def initialize(action, argv)
        action = "upgrade" if %w[stats config].include?(action)
        require "cmd/#{action}"
        @argv = argv
        @parser = AbstractCommand.command(action).parser
        @args = @parser.parse(argv)
        validate(action)
      end

      def names = args.named.to_a

      def dry_run? = args.respond_to?(:dry_run?) && args.dry_run?

      # Whether the options of `brew outdated` ask for a list even in a terminal.
      def list? = args.quiet? || !args.json.nil?

      # The packages that `brew outdated` would list, in its order.
      def outdated
        command = AbstractCommand.command("outdated").new(@argv)
        return command.send(:outdated_formulae) if args.formula? || args.vulnerable?
        return command.send(:outdated_casks) if args.cask?

        command.send(:outdated_formulae_casks).flatten
      end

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

      # Homebrew only checks these when it runs, but by then `brew upgrade` is always called with names.
      def validate(action)
        return unless %w[upgrade outdated].include?(action)
        raise UsageError, "`--build-from-source` requires at least one formula." if
          action == "upgrade" && args.build_from_source? && names.empty?
        raise UsageError, "`--minimum-version` requires exactly one formula or cask argument." if
          args.minimum_version.present? && names.length != 1
      end
    end
  end
end
