# typed: true
# frozen_string_literal: true

require "json"
require "time"
require "uri"
require_relative "history"

module Homebrew
  module Cooldown
    # Histories of files in homebrew/core and homebrew/cask, timed by when pull requests were merged.
    #
    # Commit dates are not used: they precede publication, sometimes by days, and are set by the author.
    class GitHubHistory
      REPOSITORIES = {
        "homebrew/core" => "homebrew-core",
        "homebrew/cask" => "homebrew-cask",
      }.freeze
      BASES = %w[main master].freeze
      COMMITS = 15
      # GitHub gives up on a query after 10 seconds and takes 1 to 3 seconds per package.
      BATCH = 3
      CONNECTIONS = 4

      def self.supports?(package) = REPOSITORIES.key?(package.tap_name)

      def initialize(client)
        @client = client
      end

      # Returns a History or Unknown for each package.
      def load(packages)
        return packages.to_h { |package| [package, rest(package)] } unless @client.authenticated?

        batches = packages.each_slice(BATCH).to_a
        results = Queue.new
        Array.new(CONNECTIONS) do
          Thread.new do
            while (batch = batches.shift)
              results << graphql(batch)
            end
          end
        end.each(&:join)
        Array.new(results.size) { results.pop }.reduce({}, :merge)
      end

      private

      def graphql(packages)
        fields = packages.each_with_index.map do |package, index|
          path = package.path.to_json
          <<~GRAPHQL
            p#{index}: repository(owner: "Homebrew", name: "#{REPOSITORIES.fetch(package.tap_name)}") {
              object(expression: "HEAD") { ... on Commit { history(path: #{path}, first: #{COMMITS}) {
                pageInfo { hasNextPage }
                nodes {
                  oid
                  file(path: #{path}) { object { ... on Blob { text isTruncated } } }
                  associatedPullRequests(first: 5) { nodes { mergedAt baseRefName } }
                }
              } } }
            }
          GRAPHQL
        end
        data = @client.graphql("query {\n#{fields.join}}")

        packages.each_with_index.to_h do |package, index|
          history = data.dig("p#{index}", "object", "history")
          next [package, Unknown.new("no history returned by GitHub")] unless history

          entries = history.fetch("nodes").map do |node|
            blob = node.dig("file", "object")
            pulls = node.dig("associatedPullRequests", "nodes").map do |pull|
              [pull["mergedAt"], pull["baseRefName"]]
            end
            Entry.new(sha: node.fetch("oid"), source: (blob["text"] if blob && !blob["isTruncated"]),
                      published_at: merged_at(pulls))
          end
          [package, History.new(entries:, complete: !history.dig("pageInfo", "hasNextPage"))]
        end
      rescue Unknown => e
        # One slow or broken package must not affect the others, so ask for each one alone.
        return { packages.first => e } if packages.one?

        packages.reduce({}) { |all, package| all.merge(graphql([package])) }
      end

      def rest(package)
        repository = "Homebrew/#{REPOSITORIES.fetch(package.tap_name)}"
        query = URI.encode_www_form(path: package.path, per_page: COMMITS)
        commits = @client.rest("repos/#{repository}/commits?#{query}")
        entries = commits.map do |commit|
          sha = commit.fetch("sha")
          Entry.new(sha:, source: -> { @client.raw(repository, sha, package.path) }, published_at: lambda {
            pulls = @client.rest("repos/#{repository}/commits/#{sha}/pulls")
            merged_at(pulls.map { |pull| [pull["merged_at"], pull.dig("base", "ref")] })
          })
        end
        History.new(entries:, complete: entries.length < COMMITS)
      rescue Unknown => e
        e
      end

      # The latest merge is the safe choice if a commit belongs to several pull requests.
      def merged_at(pulls)
        pulls.filter_map { |time, base| Time.parse(time) if time && BASES.include?(base) }.max
      end
    end
  end
end
