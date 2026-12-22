# typed: true
# frozen_string_literal: true

module Homebrew
  module Cooldown
    # How a cooldown would have worked out for past versions of a package.
    class Frequency
      WEEK = 7 * 24 * 3600

      # `starts` are the times when versions appeared, oldest first. One of them should be before `from`.
      def initialize(starts:, from:, now:)
        @versions = starts.zip([*starts.drop(1), now])
        @from = [from, starts.first].compact.max
        @now = now
      end

      def releases = @versions.count { |start, _| start >= @from }

      # The shortest and the median time in seconds between two versions of the period. Empty if it has
      # fewer than two.
      def gaps
        gaps = @versions[0...-1].filter_map { |start, stop| stop - start if start >= @from }.sort
        return [] if gaps.empty?

        middle = gaps.length / 2
        median = gaps.fetch(middle)
        median = (gaps.fetch(middle - 1) + median) / 2 if gaps.length.even?
        [gaps.first, median]
      end

      # How many new versions were replaced by the next one before they were old enough. The current
      # version is not counted, as it can still become old enough.
      def missed(hours)
        @versions[0...-1].count { |start, stop| start >= @from && stop - start < hours * 3600 }
      end

      # The share of the time in which the current version was old enough.
      def available(hours)
        return 0.0 if @versions.empty? || @now <= @from

        seconds = @versions.sum { |start, stop| [stop - [start + (hours * 3600), @from].max, 0].max }
        seconds / (@now - @from)
      end

      # The longest time in seconds from a new version until one was old enough.
      def longest_wait(hours)
        longest = 0
        waiting_since = nil
        @versions.each do |start, stop|
          waiting_since ||= start
          ready = start + (hours * 3600)
          longest = [longest, [ready, stop].min - waiting_since].max
          waiting_since = nil if ready <= stop
        end
        longest
      end

      # Whether new versions come so often that the cooldown gets in the way.
      def frequent?(hours)
        releases >= 3 && (available(hours) < 0.5 || longest_wait(hours) > WEEK)
      end
    end
  end
end
