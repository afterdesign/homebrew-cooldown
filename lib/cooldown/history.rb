# typed: true
# frozen_string_literal: true

require "digest"
require_relative "model"
require_relative "fingerprint"

module Homebrew
  module Cooldown
    # One commit that touched a package file. `source` and `published_at` may be callables, so that
    # sources with one request per value only fetch what is needed.
    class Entry
      attr_reader :sha

      def initialize(sha:, source:, published_at:)
        @sha = sha
        @source = source
        @published_at = published_at
      end

      def source
        @source = @source.call if @source.respond_to?(:call)
        @source
      end

      def published_at
        @published_at = @published_at.call if @published_at.respond_to?(:call)
        @published_at
      end
    end

    # The newest commits of a package file, newest first.
    class History
      attr_reader :entries

      def initialize(entries:, complete:)
        @entries = entries
        @complete = complete
      end

      # Finds when the definition with the given checksum started to provide its current version.
      def publication(kind:, checksum:)
        anchor = entries.index { |entry| entry.source && Digest::SHA256.hexdigest(entry.source) == checksum }
        raise Unknown, "current definition not found in recent Git history" unless anchor

        fingerprint = Fingerprint.for(entries.fetch(anchor).source, kind)
        raise Unknown, "no version found in the definition" if fingerprint.empty?

        start = anchor
        while (older = entries[start + 1])
          break if older.source.nil? || Fingerprint.for(older.source, kind) != fingerprint

          start += 1
        end
        truncated = !@complete && start == entries.length - 1

        # A commit pushed without a pull request has no trustworthy time of its own. A later commit
        # with the same version can only make the version look younger.
        start.downto(anchor) do |index|
          time = entries.fetch(index).published_at
          return Publication.new(time:, at_least: truncated || index != start) if time
        end
        raise Unknown, "no publication time found on GitHub"
      end
    end
  end
end
