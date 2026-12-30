# typed: true
# frozen_string_literal: true

require "json"
require "time"
require_relative "policy"
require_relative "table"

module Homebrew
  module Cooldown
    # Renders decisions as a table or JSON.
    class Report
      HEADERS = %w[Package Versions Age Decision Reason].freeze
      AGE = 2
      BAR = 10
      USUAL_REASON = "available in 1d 18h"
      LABELS = { allow: "ok", hold: "hold", skip: "skip" }.freeze
      COLORS = { allow: :green, hold: :yellow, skip: :dim }.freeze

      # `width` is that of the terminal, or nil if the text goes elsewhere.
      def initialize(decisions, hours:, now:, style: Style.new, width: nil)
        @decisions = decisions
        @hours = hours
        @now = now
        @style = style
        @width = width
      end

      def text
        [*table(bars: bars?), *@decisions.flat_map { |decision| notes(decision) }].join("\n")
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

      def table(bars:, style: @style)
        headers = HEADERS
        rows = @decisions.map { |decision| row(decision) }
        colored = [HEADERS.index("Decision")]
        if bars
          # The heading for the age goes above the bar, which has a column of its own.
          headers = HEADERS.dup.insert(AGE + 1, "")
          rows = rows.zip(@decisions).map { |cells, decision| cells.insert(AGE, bar(decision.check)) }
          colored = [AGE, headers.index("Decision")]
        end
        Table.lines(headers, rows, style:, colored:,
                    colors: @decisions.map { |decision| COLORS.fetch(decision.action) })
      end

      # Only in a terminal, and only if the usual reason still fits. Longer ones may wrap.
      def bars?
        return false unless @width

        header = table(bars: true, style: Style.new).first
        header.length - HEADERS.last.length + USUAL_REASON.length <= @width
      end

      # How much of its own cooldown a version has behind it. Only full once that has ended.
      def bar(check)
        return "" unless check.age

        threshold = check.hours * 3600
        filled = BAR
        filled = (BAR * check.age / threshold).floor.clamp(0, BAR) if check.age < threshold
        ("█" * filled) + ("░" * (BAR - filled))
      end

      def age(check)
        return "unknown" unless check.age

        text = Format.duration(check.age)
        check.publication.at_least ? ">#{text}" : text
      end

      def check_hash(check)
        published_at = check.publication&.time
        { published_at: published_at&.utc&.iso8601, published_at_or_before: check.publication&.at_least,
          threshold_hours: check.hours,
          age_hours: check.age && (check.age / 3600.0).floor(1) }
      end
    end
  end
end
