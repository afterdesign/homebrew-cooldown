# typed: true
# frozen_string_literal: true

require "json"
require_relative "table"

module Homebrew
  module Cooldown
    # Shows every rule that decides whether a package has to wait.
    class ConfigReport
      FIXED = [
        "The rule of a package also applies when it is a dependency of another package.",
        "An unknown age or an API error holds a package, whatever its cooldown.",
        "Upgrades of formulae that are proven to fix a CVE do not wait. New installations and casks do.",
        "For one run, --hours replaces all cooldowns and --ignore-cooldown skips those of single packages.",
      ].freeze

      # `installed` has the full names of installed packages for each kind.
      def initialize(rules, file:, installed:, style: Style.new)
        @rules = rules
        @file = file
        @installed = installed
        @style = style
      end

      def text
        hours, source = @rules.default
        path = @file.path
        path += " (does not exist yet)" unless @file.exist?
        lines = ["Config file: #{path}", "Default cooldown: #{Format.hours(hours)} (#{source})", ""]
        if entries.empty?
          lines << "No rules for single packages. Add one with e.g. `brew cooldown config set mise 12h`."
        else
          rows = entries.map do |entry|
            [entry[:name], entry[:type], Format.hours(entry[:hours]), entry[:installed] ? "yes" : "no"]
          end
          lines.concat(Table.lines(%w[Package Type Cooldown Installed], rows, style: @style))
          lines.push("", "--hours replaces the rules above in this run.") if @rules.overridden?
        end
        [*lines, "", @style.apply(:bold, "Always:"), *FIXED.map { |rule| "- #{rule}" }].join("\n")
      end

      def json
        hours, source = @rules.default
        JSON.pretty_generate(config_file: @file.path, default: { hours:, source: }, packages: entries)
      end

      private

      def entries
        @entries ||= { formula: @rules.formulae, cask: @rules.casks }.flat_map do |type, rules|
          rules.sort.map { |name, hours| { name:, type:, hours:, installed: @installed.fetch(type).include?(name) } }
        end
      end
    end
  end
end
