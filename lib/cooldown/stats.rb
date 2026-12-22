# typed: true
# frozen_string_literal: true

require "json"
require_relative "frequency"
require_relative "table"

module Homebrew
  module Cooldown
    # Shows which packages get new versions so often that they rarely get past the cooldown.
    class Stats
      HEADERS = ["Package", "Type", "New version", "Cooldown", "Upgrade possible", "Longest block"].freeze
      # Cooldowns to suggest, in hours.
      SHORTER = [24, 12, 6].freeze

      Item = Struct.new(:package, :hours, :frequency, :error, keyword_init: true) do
        def frequent? = !error && frequency.frequent?(hours)

        # Homebrew does not upgrade these without `--greedy` or their name.
        def self_updating? = !package.formula? && package.source&.auto_updates == true

        # The longest shorter cooldown that would not get in the way.
        def suggestion
          SHORTER.find { |shorter| shorter < hours && !frequency.frequent?(shorter) } if frequent? && !self_updating?
        end
      end

      # `starts` has the times of versions or an Unknown for each package. With `all`, packages without
      # frequent versions are listed too.
      def initialize(starts, rules:, days:, now: Time.now, all: false, style: Style.new)
        @days = days
        @all = all
        @style = style
        from = now - (days * 24 * 3600)
        @items = starts.map do |package, times|
          hours = rules.hours(package)
          next Item.new(package:, hours:, error: times.message) if times.is_a?(Unknown)
          next Item.new(package:, hours:, error: "no versions found") if times.empty?

          Item.new(package:, hours:, frequency: Frequency.new(starts: times, from:, now:))
        end
        # Packages that update themselves come last, as the cooldown rarely matters for them.
        @items.sort_by! do |item|
          [item.error ? 1 : 0, item.self_updating? ? 1 : 0, item.error ? 0 : available(item), item.package.name]
        end
      end

      def text
        failed, known = @items.partition(&:error)
        frequent = known.select(&:frequent?)
        shown = frequent
        shown = known if @all
        lines = []
        lines.push(*table(shown), "") if shown.any?
        lines << "#{frequent.length} of #{known.length} packages get new versions so often that the cooldown " \
                 "blocks them most of the time or for over a week."
        lines.concat(explanation(frequent.first)) if frequent.any?
        if frequent.any?(&:self_updating?)
          lines.push("", "* Updates itself. `brew upgrade` skips it unless you name it or use --greedy.")
        end
        lines.concat(suggestions(frequent))
        lines << "" if failed.any?
        failed.group_by(&:error).each do |error, items|
          names = items.map { |item| item.package.name }.join(", ")
          lines << "Not checked (#{error}): #{names}"
        end
        lines.join("\n")
      end

      def json
        JSON.pretty_generate(days: @days, packages: @items.map { |item| hash(item) })
      end

      private

      def available(item) = item.frequency.available(item.hours)

      def table(items)
        rows = items.map do |item|
          type = item.package.kind.to_s
          type += " *" if item.self_updating?
          interval = item.frequency.interval
          interval = interval ? "every #{Format.duration(interval)}" : "none"
          [item.package.name, type, interval, Format.hours(item.hours), possible(item),
           Format.duration(item.frequency.longest_wait(item.hours))]
        end
        colors = items.map { |item| item.frequent? ? :yellow : :green }
        Table.lines(HEADERS, rows, style: @style, colored: 4, colors:)
      end

      def possible(item)
        period = item.frequency.period / 86_400
        days = (available(item) * period).round
        "#{days} of #{period.round} days"
      end

      # Puts the first row into words.
      def explanation(item)
        name = item.package.name
        interval = Format.duration(item.frequency.interval)
        longest = Format.duration(item.frequency.longest_wait(item.hours))
        hours = Format.hours(item.hours)
        ["",
         "For example, #{name} got a new version every #{interval} on average, and each one restarted",
         "the #{hours} cooldown. So an upgrade was only possible on #{possible(item)}, and once you would",
         "have had to wait #{longest} for a version that was old enough."]
      end

      def suggestions(items)
        items = items.select(&:suggestion)
        return [] if items.empty?

        commands = items.map do |item|
          command = "brew cooldown config set --#{item.package.kind} #{item.package.name} #{item.suggestion}h"
          "  #{@style.apply(:bold, command)}"
        end
        ["", "A shorter cooldown would block these packages less, but also protect them less:", *commands]
      end

      def hash(item)
        base = { name: item.package.name, type: item.package.kind, cooldown_hours: item.hours, error: item.error }
        return base if item.error

        { **base, versions: item.frequency.releases, period_days: (item.frequency.period / 86_400).round(1),
          upgrade_possible_days: (available(item) * item.frequency.period / 86_400).round(1),
          longest_block_hours: (item.frequency.longest_wait(item.hours) / 3600.0).round(1),
          frequent: item.frequent?, updates_itself: item.self_updating?, suggested_hours: item.suggestion }
      end
    end
  end
end
