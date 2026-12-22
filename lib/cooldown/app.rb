# typed: true
# frozen_string_literal: true

require_relative "ages"
require_relative "cves"
require_relative "policy"
require_relative "report"

module Homebrew
  module Cooldown
    # Runs one subcommand: plan, look up ages, decide, report and delegate to Homebrew.
    class App
      ACTIONS = %w[outdated upgrade install reinstall].freeze

      # `planner.plan(action, names)` returns packages. `brew` is called with an environment and the
      # arguments of a `brew` command, and returns whether it succeeded. `options` are passed on to
      # `brew` for each kind of package.
      def initialize(planner:, ages:, cves:, brew:, out:, err:, hours:, now: Time.now, dry_run: false,
                     json: false, ignored: [], excluded: [], options: {})
        @planner = planner
        @ages = ages
        @cves = cves
        @brew = brew
        @out = out
        @err = err
        @hours = hours
        @now = now
        @dry_run = dry_run
        @json = json
        @ignored = ignored
        @excluded = excluded
        @options = options
      end

      # Returns whether everything that was asked for could be done.
      def run(action, names = [])
        decisions = decide(@planner.plan(action, names))
        report(decisions)
        return true if action == "outdated"

        succeeded = commands(action, decisions.select(&:allowed?)).map do |environment, arguments|
          run_brew(environment, arguments)
        end.all?
        held = decisions.select(&:held?)
        if held.any? && names.any?
          held_names = held.map { |decision| decision.package.name }
          @err.puts "Held by the cooldown: #{held_names.join(", ")}"
          skip = override(held)
          retry_command = [action, "--ignore-cooldown=#{skip}", *@options.values.flatten.uniq, *names]
          @err.puts "To install anyway: brew cooldown #{Format.command(retry_command)}" if skip != ""
          return false
        end
        succeeded
      end

      # The `brew` commands for the allowed packages, as pairs of environment and arguments.
      #
      # Packages whose dependents must stay behind go first and separately, as the setting that
      # keeps Homebrew from upgrading dependents applies to a whole command.
      def commands(action, decisions)
        alone, together = decisions.partition(&:without_dependents?)
        groups = [[alone, { "HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK" => "1" }], [together, {}]]
        groups.flat_map do |group, environment|
          group.group_by { |decision| decision.package.kind }.map do |kind, members|
            names = members.map { |decision| decision.package.name }
            [environment, [action, "--#{kind}", *@options.fetch(kind, []), *names]]
          end
        end
      end

      private

      def decide(packages)
        @ages.load(packages.flat_map { |package| [package, *package.dependencies, *package.dependents] })
        policy = Policy.new(ages: @ages, hours: @hours, now: @now, ignored: @ignored, excluded: @excluded,
                            cves: @cves)
        packages.map { |package| policy.decide(package) }
      end

      def report(decisions)
        report = Report.new(decisions, hours: @hours, now: @now)
        if @json
          @out.puts report.json
        elsif decisions.empty?
          @out.puts "Nothing to do."
        else
          @out.puts report.text
        end
        @out.flush
      end

      # The packages that have to be named for all of `held` to pass.
      def override(held)
        blockers = held.flat_map(&:blockers).map { |blocker| blocker.package.name }
        (@ignored + blockers).uniq.join(",")
      end

      def run_brew(environment, arguments)
        if @dry_run
          settings = environment.map { |name, value| "#{name}=#{value} " }.join
          (@json ? @err : @out).puts "Would run: #{settings}brew #{Format.command(arguments)}"
          return true
        end

        @brew.call(environment, arguments)
      end
    end
  end
end
