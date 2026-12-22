# typed: true
# frozen_string_literal: true

require "time"
require_relative "history"

module Homebrew
  module Cooldown
    # Histories of files in other taps: contents from the local clone, times from GitHub's record of
    # pushes. Commit dates are not used because the tap's authors can set them freely.
    class TapHistory
      COMMITS = 50

      # `git` responds to `clone(tap)`, `log`, `show`, `ancestor?`, `branch` and `repository`.
      def initialize(client, git)
        @client = client
        @git = git
        @pushes = {}
      end

      def load(packages) = packages.to_h { |package| [package, history(package)] }

      private

      def history(package)
        clone = @git.clone(package.tap_name)
        raise Unknown, "tap is not cloned locally" unless clone
        raise Unknown, "tap is not hosted on GitHub" unless clone.repository

        shas = clone.log(package.path, COMMITS)
        entries = shas.map do |sha|
          # The earliest known push that contains the commit. A push missing from GitHub's record or
          # from the clone can only make the version look younger.
          published_at = lambda do
            pushes = @pushes[clone.repository] ||= @client.rest(
              "repos/#{clone.repository}/activity?ref=refs/heads/#{clone.branch}&per_page=100",
            )
            times = pushes.filter_map do |push|
              Time.parse(push.fetch("timestamp")) if clone.ancestor?(sha, push.fetch("after"))
            end
            times.min
          end
          Entry.new(sha:, source: -> { clone.show(sha, package.path) }, published_at:)
        end
        History.new(entries:, complete: shas.length < COMMITS)
      rescue Unknown => e
        e
      end
    end
  end
end
