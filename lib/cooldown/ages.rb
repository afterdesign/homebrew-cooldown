# typed: true
# frozen_string_literal: true

require_relative "cache"
require_relative "github_history"
require_relative "tap_history"

module Homebrew
  module Cooldown
    # Finds publication times. Every failure becomes an Unknown, never an old age.
    class Ages
      def initialize(cache:, github:, taps:)
        @cache = cache
        @github = github
        @taps = taps
        @known = {}
      end

      def load(packages)
        missing = packages.uniq(&:key).reject { |package| @known.key?(package.key) }
        missing = missing.reject do |package|
          @known[package.key] = local(package)
        end
        official, other = missing.partition { |package| GitHubHistory.supports?(package) }
        histories = {}
        histories.merge!(@github.load(official)) if official.any?
        histories.merge!(@taps.load(other)) if other.any?
        histories.each { |package, history| @known[package.key] = resolve(package, history) }
        @cache.save
        self
      end

      def [](package)
        @known.fetch(package.key) { Unknown.new("age was not checked") }
      end

      private

      # Answers that need no request.
      def local(package)
        return Unknown.new(package.error) if package.error
        return Unknown.new("`version :latest` and HEAD cannot be dated") if package.latest
        return Unknown.new("not from a tap with a known source file") if [package.tap_name, package.path,
                                                                          package.checksum].any?(&:nil?)

        @cache.fetch(package)
      end

      def resolve(package, history)
        return history if history.is_a?(Unknown)

        publication = history.publication(kind: package.kind, checksum: package.checksum)
        @cache.store(package, publication)
        publication
      rescue Unknown => e
        e
      end
    end
  end
end
