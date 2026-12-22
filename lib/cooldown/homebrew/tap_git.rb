# typed: true
# frozen_string_literal: true

require "tap"
require "utils/popen"

module Homebrew
  module Cooldown
    # Read-only access to the local clones of taps.
    class TapGit
      # One cloned tap.
      class Clone
        attr_reader :repository

        def initialize(path, repository)
          @path = path
          @repository = repository
        end

        def branch = git("symbolic-ref", "--short", "HEAD").to_s.chomp

        def log(path, count) = git("log", "--max-count=#{count}", "--format=%H", "--", path).to_s.split

        # Hashes and commit times in ISO 8601, newest first.
        def dated_log(path) = git("log", "--format=%H %cI", "--", path).to_s.lines.map(&:split)

        def show(sha, path) = git("show", "#{sha}:#{path}")

        def ancestor?(sha, descendant)
          !git("merge-base", "--is-ancestor", sha, descendant).nil?
        end

        private

        def git(*args)
          output = ::Utils.popen_read("git", "-C", @path, *args, err: File::NULL)
          output if $CHILD_STATUS.success?
        end
      end

      def clone(name)
        tap = Tap.fetch(name)
        return if !tap.installed? || !tap.git?

        repository = tap.remote.to_s[%r{\A(?:https://|ssh://git@|git@)github\.com[/:]([\w.-]+/[\w.-]+?)(?:\.git)?/?\z},
                                     1]
        Clone.new(tap.path.to_s, repository)
      end
    end
  end
end
