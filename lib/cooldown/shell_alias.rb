# typed: true
# frozen_string_literal: true

module Homebrew
  module Cooldown
    # The line in a shell profile that loads the `brew` wrapper.
    class ShellAlias
      # Also matches a line that was added by hand.
      PATTERN = %r{^(?!\s*#).*/shell/brew-cooldown\.sh}

      attr_reader :profile

      def initialize(profile:, script:)
        @profile = profile
        @script = script
      end

      # Does nothing if the tap is gone, so that an old line cannot break the shell.
      def line = "[ -r \"#{@script}\" ] && . \"#{@script}\" # added by `brew cooldown alias`"

      def added? = content.match?(PATTERN)

      # Both write in place rather than replacing the file, as a profile is often a symlink.
      def add
        separator = "\n" if !content.empty? && !content.end_with?("\n")
        File.open(@profile, "a") { |file| file.write("#{separator}#{line}\n") }
      end

      def remove
        File.write(@profile, content.lines.grep_v(PATTERN).join)
      end

      private

      def content = File.exist?(@profile) ? File.read(@profile) : ""
    end
  end
end
