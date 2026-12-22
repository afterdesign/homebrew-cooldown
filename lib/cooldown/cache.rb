# typed: true
# frozen_string_literal: true

require "fileutils"
require "json"
require "time"
require_relative "model"

module Homebrew
  module Cooldown
    # Remembers publication times by definition checksum. They never change, so entries do not expire.
    # Failures are never stored.
    class Cache
      LIMIT = 5000

      def initialize(path)
        @path = path.to_s
      end

      def fetch(package)
        entry = data[key(package)]
        return unless entry.is_a?(Hash)

        Publication.new(time: Time.iso8601(entry.fetch("time")), at_least: entry.fetch("at_least"))
      rescue ArgumentError, KeyError, TypeError
        nil
      end

      def store(package, publication)
        data[key(package)] = { "time" => publication.time.utc.iso8601, "at_least" => publication.at_least }
        @changed = true
      end

      def save
        return unless @changed

        FileUtils.mkdir_p(File.dirname(@path))
        temporary = "#{@path}.#{Process.pid}"
        File.write(temporary, JSON.generate(data.to_a.last(LIMIT).to_h))
        File.rename(temporary, @path)
        @changed = false
      rescue SystemCallError
        # The cache only saves requests, so carry on without it.
        nil
      end

      private

      def key(package) = [package.tap_name, package.path, package.checksum].join(":")

      def data
        @data ||= begin
          parsed = JSON.parse(File.read(@path))
          parsed.is_a?(Hash) ? parsed : {}
        rescue SystemCallError, JSON::ParserError
          {}
        end
      end
    end
  end
end
