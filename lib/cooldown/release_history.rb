# typed: true
# frozen_string_literal: true

require "json"
require "time"
require_relative "fingerprint"
require_relative "github_history"

module Homebrew
  module Cooldown
    # When versions of packages in homebrew/core and homebrew/cask appeared.
    #
    # Uses commit dates, unlike the cooldown itself. They are close enough for statistics and need fewer
    # requests.
    class ReleaseHistory
      PAGE = 40
      PAGES = 10
      CONNECTIONS = 6

      def initialize(client)
        @client = client
      end

      # Returns the times, oldest first and back to before `from`, or Unknown for each package.
      def load(packages, from:)
        queue = packages.dup
        results = Queue.new
        Array.new(CONNECTIONS) do
          Thread.new do
            while (package = queue.shift)
              results << [package, starts(package, from)]
            end
          end
        end.each(&:join)
        Array.new(results.size) { results.pop }.to_h
      end

      private

      def starts(package, from)
        return Unknown.new("not in homebrew/core or homebrew/cask") unless GitHubHistory.supports?(package)

        commits = []
        cursor = nil
        PAGES.times do
          history = page(package, cursor)
          commits.concat(history.fetch("nodes"))
          break if !history.dig("pageInfo", "hasNextPage") || commits.empty?
          break if Time.parse(commits.last.fetch("committedDate")) < from

          cursor = history.dig("pageInfo", "endCursor")
        end
        versions(commits.reverse, package.kind)
      rescue Unknown => e
        e
      end

      def versions(commits, kind)
        previous = nil
        commits.filter_map do |commit|
          blob = commit.dig("file", "object")
          next if blob.nil? || blob["isTruncated"]

          fingerprint = Fingerprint.for(blob.fetch("text"), kind)
          next if fingerprint == previous

          previous = fingerprint
          Time.parse(commit.fetch("committedDate"))
        end.sort
      end

      def page(package, cursor)
        path = package.path.to_json
        after = ", after: #{cursor.to_json}" if cursor
        data = @client.graphql(<<~GRAPHQL)
          query { repository(owner: "Homebrew", name: "#{GitHubHistory::REPOSITORIES.fetch(package.tap_name)}") {
            object(expression: "HEAD") { ... on Commit { history(path: #{path}, first: #{PAGE}#{after}) {
              pageInfo { hasNextPage endCursor }
              nodes { committedDate file(path: #{path}) { object { ... on Blob { text isTruncated } } } }
            } } }
          } }
        GRAPHQL
        data.dig("repository", "object", "history") || raise(Unknown, "no history returned by GitHub")
      end
    end
  end
end
