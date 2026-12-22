# typed: true
# frozen_string_literal: true

require "json"
require_relative "frequency"
require_relative "table"

module Homebrew
  module Cooldown
    # Shows which packages get new versions so often that they rarely get past the cooldown.
    class Stats
      HEADERS = ["Package", "Type", "Time between versions", "Cooldown", "Missed updates", "Longest block"].freeze
      # Cooldowns to suggest, in hours.
      SHORTER = [24, 12, 6].freeze

      Item = Struct.new(:package, :hours, :frequency, :error, keyword_init: true) do
        def frequent?(cooldown = hours) = !error && frequency.frequent?(cooldown)

        # Homebrew does not upgrade these without `--greedy` or their name.
        def self_updating? = !package.formula? && package.source&.auto_updates == true

        # The longest shorter cooldown that would not get in the way.
        def suggestion
          SHORTER.find { |shorter| shorter < hours && !frequency.frequent?(shorter) } if frequent? && !self_updating?
        end

        def missed(cooldown) = frequency.missed(cooldown)
      end

      # `starts` has the times of versions or an Unknown for each package. With `all`, packages without
      # frequent versions are listed too. `trial` is a cooldown in hours to compare the rules with.
      def initialize(starts, rules:, days:, now: Time.now, all: false, trial: nil, style: Style.new)
        @days = days
        @all = all
        @trial = trial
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
          [item.error ? 1 : 0, item.self_updating? ? 1 : 0, item.error ? 0 : item.frequency.available(item.hours),
           item.package.name]
        end
      end

      def text
        failed, known = @items.partition(&:error)
        frequent = known.select(&:frequent?)
        shown = known.select { |item| @all || item.frequent? || (@trial && item.frequent?(@trial)) }
        lines = []
        lines.push(*table(shown), "") if shown.any?
        lines << "#{frequent.length} of #{known.length} packages get new versions so often that the cooldown " \
                 "blocks them most of the time or for over a week."
        if @trial
          blocked = known.count { |item| item.frequent?(@trial) }
          lines << "With a cooldown of #{Format.hours(@trial)} for all packages, it would be #{blocked}."
        end
        lines.concat(explanation(frequent.first)) if frequent.any?
        if shown.any?(&:self_updating?)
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

      def table(items)
        rows = items.map do |item|
          type = item.package.kind.to_s
          type += " *" if item.self_updating?
          missed = compare(item) { |hours| item.missed(hours) }
          [item.package.name, type, between(item.frequency), compare(item) { |hours| Format.hours(hours) },
           "#{missed} of #{item.frequency.releases}",
           compare(item) { |hours| Format.duration(item.frequency.longest_wait(hours)) }]
        end
        colors = items.map do |item|
          next :yellow if item.frequent?(@trial || item.hours)

          :green
        end
        Table.lines(HEADERS, rows, style: @style, colored: 4, colors:)
      end

      def between(frequency)
        shortest, average, longest = frequency.gaps&.map { |gap| Format.duration(gap) }
        return "#{shortest} to #{longest}, avg #{average}" if shortest
        return "only one version" if frequency.releases == 1

        "no new versions"
      end

      # The value for the current cooldown and, if there is one, for the trial.
      def compare(item, &block) = [item.hours, @trial].compact.map(&block).join(" -> ")

      # Puts the first row into words.
      def explanation(item)
        name = item.package.name
        shortest, average, = item.frequency.gaps.map { |gap| Format.duration(gap) }
        longest = Format.duration(item.frequency.longest_wait(item.hours))
        hours = Format.hours(item.hours)
        releases = item.frequency.releases
        missed = item.missed(item.hours)
        lines = ["",
                 "For example, #{name} got #{releases} new versions, one every #{average} on average and two",
                 "of them only #{shortest} apart. With a cooldown of #{hours}, #{missed} of them could never be",
                 "installed, as the next one came out before the cooldown was over. The longest wait for",
                 "a version you could install was #{longest}."]
        return lines unless @trial

        longest = Format.duration(item.frequency.longest_wait(@trial))
        lines << "With #{Format.hours(@trial)}, it would be #{item.missed(@trial)} of #{releases}, and the longest " \
                 "wait #{longest}."
      end

      def suggestions(items)
        commands = items.filter_map do |item|
          hours = item.suggestion
          hours = @trial if @trial
          next if hours.nil? || item.self_updating? || hours >= item.hours

          command = "brew cooldown config set --#{item.package.kind} #{item.package.name} #{hours}h"
          "  #{@style.apply(:bold, command)}"
        end
        return [] if commands.empty?

        intro = "A shorter cooldown would block these packages less, but also protect them less:"
        intro = "To use #{Format.hours(@trial)} for these packages, which also protects them less:" if @trial
        ["", intro, *commands]
      end

      def hash(item)
        base = { name: item.package.name, type: item.package.kind, cooldown_hours: item.hours, error: item.error }
        return base if item.error

        gaps = item.frequency.gaps || []
        shortest, average, longest = gaps.map { |gap| (gap / 3600.0).round(1) }
        result = { **base, versions: item.frequency.releases, shortest_gap_hours: shortest,
                   average_gap_hours: average, longest_gap_hours: longest,
                   **outcome(item, item.hours), updates_itself: item.self_updating?,
                   suggested_hours: item.suggestion }
        result[:trial] = { cooldown_hours: @trial, **outcome(item, @trial) } if @trial
        result
      end

      def outcome(item, hours)
        longest = (item.frequency.longest_wait(hours) / 3600.0).round(1)
        { missed_updates: item.missed(hours), longest_block_hours: longest, frequent: item.frequent?(hours) }
      end
    end
  end
end
