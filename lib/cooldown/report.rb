# typed: true
# frozen_string_literal: true

require "json"
require "time"
require_relative "policy"
require_relative "style"

module Homebrew
  module Cooldown
    # Renders decisions as a table or JSON.
    class Report
      HEADERS = %w[Package Versions Age Decision Reason].freeze
      LABELS = { allow: "ok", hold: "hold", skip: "skip" }.freeze
      COLORS = { allow: :green, hold: :yellow, skip: :dim }.freeze

      def initialize(decisions, hours:, now:, style: Style.new)
        @decisions = decisions
        @hours = hours
        @now = now
        @style = style
      end

      def text
        rows = [HEADERS, *@decisions.map { |decision| row(decision) }]
        widths = HEADERS.each_index.map { |index| rows.map { |row| row.fetch(index).length }.max }
        widths[-1] = 0
        header, *lines = rows.map do |row|
          row.each_with_index.map { |cell, index| cell.ljust(widths.fetch(index)) }
        end
        lines.zip(@decisions) do |cells, decision|
          cells[0] = @style.apply(:bold, cells.fetch(0))
          cells[3] = @style.apply(COLORS.fetch(decision.action), cells.fetch(3))
        end
        lines.map! { |cells| cells.join("  ") }
        header = @style.apply(:bold, header.join("  "))
        [header, *lines, *@decisions.flat_map { |decision| notes(decision) }].join("\n")
      end

      def json
        JSON.pretty_generate(threshold_hours: @hours, checked_at: @now.utc.iso8601,
                             packages: @decisions.map { |decision| decision_hash(decision) })
      end

      # The table cells of one decision.
      def row(decision)
        package = decision.package
        versions = package.version.to_s
        versions = "#{package.installed.join(", ")} -> #{versions}" if package.installed?
        [package.name, versions, age(decision.check), LABELS.fetch(decision.action), decision.reason]
      end

      # Lines below the table about one decision.
      def notes(decision)
        name = decision.package.name
        lines = []
        if decision.exempt_dependencies.any?
          lines << "#{name}: also installs dependencies in cooldown: #{decision.exempt_dependencies.join(", ")}"
        end
        lines << "#{name}: CVEs without a proven fix: #{decision.cves_remaining.join(", ")}" if
          decision.cves_remaining.any?
        if decision.allowed? && decision.without_dependents?
          lines << "#{name}: these packages use it and stay outdated; they may need an upgrade to keep working: " \
                   "#{decision.held_dependents.join(", ")}"
        end
        lines
      end

      # The JSON object of one decision.
      def decision_hash(decision)
        package = decision.package
        {
          name:                package.name,
          type:                package.kind,
          installed_versions:  Array(package.installed),
          current_version:     package.version,
          **check_hash(decision.check),
          decision:            decision.action,
          reason:              decision.reason,
          available_at:        decision.available_at&.utc&.iso8601,
          blockers:            decision.blockers.map do |blocker|
            { name: blocker.package.name, version: blocker.package.version, role: blocker.role || :package,
              **check_hash(blocker), reason: blocker.reason, available_at: blocker.available_at&.utc&.iso8601 }
          end,
          cves_fixed:          decision.cves_fixed,
          cves_remaining:      decision.cves_remaining,
          exempt_dependencies: decision.exempt_dependencies.map { |item| { name: item.name, version: item.version } },
          held_dependents:     decision.held_dependents.map { |item| { name: item.name, version: item.version } },
        }
      end

      private

      def age(check)
        return "unknown" unless check.age

        text = Format.duration(check.age)
        check.publication.at_least ? ">#{text}" : text
      end

      def check_hash(check)
        published_at = check.publication&.time
        { published_at: published_at&.utc&.iso8601, published_at_or_before: check.publication&.at_least,
          age_hours: check.age && (check.age / 3600.0).floor(1) }
      end
    end
  end
end
