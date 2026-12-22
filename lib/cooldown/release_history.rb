# typed: true
# frozen_string_literal: true

require "json"
require "time"
require_relative "fingerprint"
require_relative "github_history"

module Homebrew
  module Cooldown
    # When versions of packages appeared. Reads homebrew/core and homebrew/cask from GitHub and other taps
    # from their local clones.
    #
    # Uses commit dates, unlike the cooldown itself. They are close enough for statistics and need fewer
    # requests.
    class ReleaseHistory
      PAGE = 40
      PAGES = 10
      CONNECTIONS = 6

      # `git.clone(tap)` returns a clone that responds to `dated_log` and `show`, or nil.
      def initialize(client, git)
        @client = client
        @git = git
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
        return Unknown.new("not from a tap") if package.tap_name.nil? || package.path.nil?

        commits = if GitHubHistory.supports?(package)
          github(package, from)
        else
          local(package, from)
        end
        versions(commits.reverse, package.kind)
      rescue Unknown => e
        e
      end

      # Commits newest first, back to one before `from`.
      def github(package, from)
        commits = []
        cursor = nil
        PAGES.times do
          history = page(package, cursor)
          commits.concat(history.fetch("nodes"))
          break if !history.dig("pageInfo", "hasNextPage") || commits.empty?
          break if Time.parse(commits.last.fetch("committedDate")) < from

          cursor = history.dig("pageInfo", "endCursor")
        end
        commits.map do |commit|
          blob = commit.dig("file", "object")
          [Time.parse(commit.fetch("committedDate")), (blob["text"] if blob && !blob["isTruncated"])]
        end
      end

      def local(package, from)
        clone = @git.clone(package.tap_name)
        raise Unknown, "tap is not cloned locally" unless clone

        commits = []
        clone.dated_log(package.path).each do |sha, date|
          time = Time.parse(date)
          commits << [time, clone.show(sha, package.path)]
          break if time < from
        end
        commits
      end

      def versions(commits, kind)
        previous = nil
        commits.filter_map do |time, source|
          next if source.nil?

          fingerprint = Fingerprint.for(source, kind)
          next if fingerprint == previous

          previous = fingerprint
          time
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
