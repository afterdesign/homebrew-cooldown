# typed: true
# frozen_string_literal: true

require_relative "model"

module Homebrew
  module Cooldown
    # The minimum ages, in hours. The first of these applies:
    # `--hours`, the rule for the package, `$HOMEBREW_COOLDOWN_HOURS`, the default in the file, 48.
    class Rules
      BUILT_IN = 48

      attr_reader :formulae, :casks

      def initialize(option: nil, environment: nil, default: nil, formulae: {}, casks: {})
        @option = option
        @environment = environment
        @default = default
        @formulae = formulae
        @casks = casks
      end

      def hours(package)
        rules = @casks
        rules = @formulae if package.formula?
        @option || rules[package.name] || default_hours
      end

      def default_hours = default.first

      # The hours that apply without a rule for the package, and where they come from.
      def default
        return [@option, "--hours"] if @option
        return [@environment, "HOMEBREW_COOLDOWN_HOURS"] if @environment
        return [@default, "config file"] if @default

        [BUILT_IN, "built-in"]
      end

      # The rules as they are without `--hours`.
      def configured
        self.class.new(environment: @environment, default: @default, formulae: @formulae, casks: @casks)
      end

      # Whether `--hours` replaces the rules for packages.
      def overridden? = !@option.nil?
    end
  end
end
