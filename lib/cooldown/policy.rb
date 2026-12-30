# typed: true
# frozen_string_literal: true

require_relative "model"

module Homebrew
  module Cooldown
    # Whether one package version is old enough. `role` is nil for the package itself.
    Check = Struct.new(:package, :role, :hours, :state, :publication, :age, :available_at, :reason,
                       keyword_init: true) do
      def ok? = [:old_enough, :ignored].include?(state)
    end

    # The outcome for one requested or outdated package.
    Decision = Struct.new(:package, :action, :reason, :check, :blockers, :cves_fixed, :cves_remaining,
                          :exempt_dependencies, :held_dependents, keyword_init: true) do
      def allowed? = action == :allow

      def held? = action == :hold

      # Homebrew would otherwise also upgrade outdated packages that use this one.
      def without_dependents? = !Array(held_dependents).empty?

      # When every blocker will be old enough, or nil if that is not known.
      def available_at
        return if !held? || blockers.empty? || blockers.any? { |blocker| blocker.available_at.nil? }

        blockers.map(&:available_at).max
      end
    end

    # The known CVEs of an installed formula, split by whether the new version is proven to fix them.
    CveResult = Struct.new(:fixed, :remaining, :note, keyword_init: true)

    # Decides which packages may be installed.
    class Policy
      # The table names this many blockers. JSON has all of them.
      REASONS = 3

      # `cves` is called with a package and returns a CveResult. It is only used for blocked upgrades.
      def initialize(ages:, rules:, now:, ignored: [], excluded: [], cves: nil)
        @ages = ages
        @rules = rules
        @now = now
        @ignored = ignored
        @excluded = excluded
        @cves = cves
      end

      def decide(package)
        own = check(package)
        base = { package:, check: own, blockers: [], cves_fixed: [], cves_remaining: [],
                 exempt_dependencies: [], held_dependents: [] }
        return Decision.new(**base, action: :skip, reason: "excluded with --exclude") if excluded?(package)
        return Decision.new(**base, action: :skip, reason: "pinned at #{package.pinned}") if package.pinned
        return Decision.new(**base, action: :hold, reason: package.error) if package.error

        dependencies = package.dependencies.map { |dependency| check(dependency, role: :dependency) }
        excluded = dependencies.select { |dependency| excluded?(dependency.package) }
        if excluded.any?
          names = excluded.map { |dependency| dependency.package.name }.join(", ")
          return Decision.new(**base, action: :hold, reason: "needs excluded dependency #{names}")
        end

        # An excluded dependent must stay as it is, but does not stop this package.
        excluded_dependents, dependents = package.dependents.partition { |dependent| excluded?(dependent) }
        dependents = dependents.map { |dependent| check(dependent, role: :dependent) }
        blockers = [own, *dependencies, *dependents].reject(&:ok?)
        base[:held_dependents] = excluded_dependents
        if blockers.empty?
          reason = own.reason
          minimum_age = Format.duration(own.hours * 3600)
          reason = "older than #{minimum_age}" if own.state == :old_enough
          return Decision.new(**base, action: :allow, reason:)
        end

        cves = @cves&.call(package) if package.formula? && package.installed? && !package.latest
        if cves&.fixed&.any?
          young = blockers.select { |blocker| blocker.role == :dependency }.map(&:package)
          held = blockers.select { |blocker| blocker.role == :dependent }.map(&:package)
          return Decision.new(**base, action: :allow, reason: "fixes #{cves.fixed.join(", ")}",
                                      cves_fixed: cves.fixed, cves_remaining: cves.remaining,
                                      exempt_dependencies: young, held_dependents: excluded_dependents + held)
        end

        reason = blockers.first(REASONS).map { |blocker| blocker_reason(blocker) }.join("; ")
        others = blockers.length - REASONS
        reason += "; and #{others} more" if others.positive?
        reason += "; #{cves.note}" if cves&.note
        Decision.new(**base, action: :hold, blockers:, reason:, cves_remaining: cves&.remaining || [])
      end

      private

      def excluded?(package) = package.matches?(@excluded)

      def check(package, role: nil)
        age = @ages[package]
        hours = @rules.hours(package)
        threshold = hours * 3600
        if package.matches?(@ignored) && !package.error
          publication = age unless age.is_a?(Unknown)
          return Check.new(package:, role:, hours:, state: :ignored, publication:,
                           age: publication && (@now - age.time), reason: "cooldown ignored")
        end
        if age.is_a?(Unknown)
          return Check.new(package:, role:, hours:, state: :unknown,
                           reason: "age unknown: #{age.message}")
        end

        seconds = @now - age.time
        if seconds >= threshold
          Check.new(package:, role:, hours:, state: :old_enough, publication: age, age: seconds, reason: "old enough")
        else
          remaining = Format.duration(threshold - seconds)
          Check.new(package:, role:, hours:, state: :young, publication: age, age: seconds,
                    available_at: age.time + threshold, reason: "available in #{remaining}")
        end
      end

      def blocker_reason(blocker)
        return blocker.reason unless blocker.role

        "#{blocker.role} #{blocker.package}: #{blocker.reason}"
      end
    end
  end
end
