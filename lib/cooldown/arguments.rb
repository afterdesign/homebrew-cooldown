# typed: true
# frozen_string_literal: true

module Homebrew
  module Cooldown
    # Separates the options of `brew cooldown` from those of the `brew` command it stands in for.
    module Arguments
      WITH_VALUE = %w[--hours --days --exclude --ignore-cooldown].freeze
      SWITCHES = %w[--json --dry-run -n].freeze
      GLOBAL = %w[-d --debug -q --quiet -v --verbose].freeze

      # Returns the arguments for `brew cooldown`, with the subcommand, and all others.
      def self.split(argv)
        own = []
        others = []
        action = nil
        rest = argv.dup
        while (argument = rest.shift)
          if argument == "--"
            others.push(argument, *rest)
            break
          elsif WITH_VALUE.include?(argument)
            own.push(argument, *rest.shift(1))
          elsif SWITCHES.include?(argument) || WITH_VALUE.include?(argument[/\A[^=]+(?==)/])
            own << argument
          elsif action.nil? && !argument.start_with?("-")
            action = argument
            own << argument
          else
            own << argument if GLOBAL.include?(argument)
            others << argument
          end
        end
        [own, others]
      end

      # The given options that apply to formulae and to casks. Homebrew refuses `--formula` together
      # with an option for casks and the other way round, but accepts both kinds without them.
      #
      # `conflicts` are groups of option names, as in Homebrew's parser.
      def self.by_kind(options, conflicts)
        { formula: "formula", cask: "cask" }.transform_values do |kind|
          refused = conflicts.select { |group| group.include?(kind) }.flatten
          options.reject do |option|
            name = option.sub(/=.*/m, "").sub(/\A--?/, "").tr("-", "_")
            %w[formula cask].include?(name) || refused.include?(name) || refused.include?(name.delete_prefix("no_"))
          end
        end
      end
    end
  end
end
