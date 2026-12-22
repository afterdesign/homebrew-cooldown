# typed: true
# frozen_string_literal: true

require "json"
require_relative "frequency"
require_relative "table"

module Homebrew
  module Cooldown
    # Shows which packages get new versions so often that they rarely get past the cooldown.
    class Stats
      HEADERS = ["Package", "Type", "Versions", "Cooldown", "Available", "Longest wait"].freeze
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
        @items.sort_by! { |item| [item.error ? 1 : 0, item.error ? 0 : available(item), item.package.name] }
      end

      def text
        failed, known = @items.partition(&:error)
        frequent = known.select(&:frequent?)
        shown = frequent
        shown = known if @all
        lines = []
        lines.push(*table(shown), "") if shown.any?
        lines << "#{frequent.length} of #{known.length} packages often got new versions before the cooldown " \
                 "of the last one was over (last #{@days} days)."
        lines << "Available: share of the time in which the current version was old enough." if shown.any?
        if frequent.any?(&:self_updating?)
          lines << "* updates itself; `brew upgrade` skips it unless you name it or use --greedy."
        end
        lines.concat(suggestions(frequent))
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
          share = (available(item) * 100).round
          [item.package.name, type, item.frequency.releases, Format.hours(item.hours),
           "#{share}%", Format.duration(item.frequency.longest_wait(item.hours))]
        end
        colors = items.map { |item| item.frequent? ? :yellow : :green }
        Table.lines(HEADERS, rows, style: @style, colored: 4, colors:)
      end

      def suggestions(items)
        items = items.select(&:suggestion)
        return [] if items.empty?

        commands = items.map do |item|
          command = "brew cooldown config set --#{item.package.kind} #{item.package.name} #{item.suggestion}h"
          "  #{@style.apply(:bold, command)}"
        end
        ["", "A shorter cooldown would help these packages, but protects them less:", *commands]
      end

      def hash(item)
        base = { name: item.package.name, type: item.package.kind, cooldown_hours: item.hours, error: item.error }
        return base if item.error

        { **base, versions: item.frequency.releases, available: available(item).round(3),
          longest_wait_hours: (item.frequency.longest_wait(item.hours) / 3600.0).round(1),
          frequent: item.frequent?, updates_itself: item.self_updating?, suggested_hours: item.suggestion }
      end
    end
  end
end
