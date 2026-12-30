# typed: true
# frozen_string_literal: true

require "shellwords"

module Homebrew
  module Cooldown
    # The age of a version could not be established, so it must be held.
    class Unknown < StandardError; end

    # A version's publication time. With `at_least`, it was published at `time` or earlier.
    Publication = Struct.new(:time, :at_least, keyword_init: true)

    # A formula or cask version that Homebrew would install. `pinned` is the version it is pinned at, if any.
    Package = Struct.new(:kind, :name, :installed, :version, :tap_name, :path, :checksum, :latest,
                         :dependencies, :dependents, :error, :source, :pinned, keyword_init: true) do
      def initialize(dependencies: [], dependents: [], **)
        super
      end

      def key = "#{kind}:#{name}"

      def formula? = kind == :formula

      def installed? = !Array(installed).empty?

      def matches?(names) = names.include?(name) || names.include?(File.basename(name))

      def to_s = "#{name} #{version}"
    end

    # Human-readable durations and errors.
    module Format
      def self.command(arguments)
        arguments.map { |text| text.match?(%r{\A[\w@%+=:,./-]+\z}) ? text : text.shellescape }.join(" ")
      end

      def self.error(error)
        error.message.to_s.strip.lines.first&.strip || error.class.name
      end

      # As in the config file.
      def self.hours(hours) = "#{hours}h"

      def self.duration(seconds)
        minutes = [(seconds / 60.0).ceil, 0].max
        days, minutes = minutes.divmod(24 * 60)
        hours, minutes = minutes.divmod(60)
        return "#{days}d #{hours}h" if days.positive?
        return "#{hours}h #{minutes}m" if hours.positive?

        "#{minutes}m"
      end
    end
  end
end
