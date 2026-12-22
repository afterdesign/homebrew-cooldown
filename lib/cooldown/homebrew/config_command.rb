# typed: true
# frozen_string_literal: true

require "cask/caskroom"
require "formula"
require_relative "../arguments"
require_relative "../config_file"
require_relative "../config_report"
require_relative "brew_command"

module Homebrew
  module Cooldown
    # Runs `brew cooldown config`.
    class ConfigCommand
      KINDS = { [] => nil, ["--formula"] => :formula, ["--cask"] => :cask }.freeze
      USAGE = "Use `brew cooldown config`, `brew cooldown config set <package> <time>` or " \
              "`brew cooldown config unset <package>`."

      def initialize(file:, rules:, dry_run:, json:, style:)
        @file = file
        @rules = rules
        @dry_run = dry_run
        @json = json
        @style = style
      end

      # Returns the text to print.
      def run(argv)
        options, words = (argv - Arguments::GLOBAL).partition { |word| word.start_with?("-") }
        return show if words.empty? && options.empty?

        raise UsageError, "`brew cooldown config` does not take #{options.join(" ")}." unless KINDS.key?(options)

        kind = KINDS.fetch(options)
        action, name, time = words
        raise UsageError, "`default` is neither a formula nor a cask." if kind && name == "default"
        return set(kind, name, time) if action == "set" && words.length == 3
        return unset(kind, name) if action == "unset" && words.length == 2

        raise UsageError, USAGE
      end

      def show
        installed = { formula: Formula.installed.map(&:full_name), cask: Cask::Caskroom.casks.map(&:full_name) }
        report = ConfigReport.new(@rules, file: @file, installed:, style: @style)
        return report.json if @json

        report.text
      end

      def set(kind, name, time)
        # Check the time before looking for the package.
        ConfigFile.hours(time)
        kind, name = find(kind, name) if name != "default"
        save("set", @file.with(kind, name, time), [kind, "#{name}: #{time}"])
      end

      # The package may no longer exist, so this only looks in the file.
      def unset(kind, name)
        current = @file.read
        kinds = [:formula, :cask].select { |item| current.fetch(item).key?(name) && [nil, item].include?(kind) }
        raise UsageError, "There are rules for a formula and a cask #{name}. Add `--formula` or `--cask`." if
          kinds.length > 1

        is_default = name == "default" && !current.fetch(:default).nil?
        raise ConfigFile::Error, "there is no rule for #{name} in #{@file.path}" if kinds.empty? && !is_default

        save("remove", @file.without(kinds.first, name), [kinds.first, name])
      end

      # The kind and full name, so that no rule is saved for a package that does not exist.
      def find(kind, name)
        command = BrewCommand.new("config", [*("--#{kind}" if kind), name])
        item = command.args.named.to_formulae_and_casks.fetch(0)
        return [:formula, item.full_name] if item.is_a?(Formula)

        [:cask, item.full_name]
      end

      def save(verb, text, rule)
        rule = rule.compact.join(" ")
        return "Would #{verb} in #{@file.path}: #{rule}" if @dry_run

        @file.write(text)
        "#{{ "set" => "Set", "remove" => "Removed" }.fetch(verb)} in #{@file.path}: #{rule}"
      end
    end
  end
end
