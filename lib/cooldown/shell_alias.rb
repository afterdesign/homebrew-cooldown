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

      # Says so if the script is gone, as `brew install` would otherwise skip the cooldown unnoticed.
      def line
        "if [ -r \"#{@script}\" ]; then . \"#{@script}\"; " \
          "else echo \"brew cooldown is not active: run 'brew cooldown alias' or remove this line " \
          "from your shell profile\" >&2; fi # added by `brew cooldown alias`"
      end

      # :none, :current, or :stale if the line loads the script of another tap.
      def state
        lines = content.lines.grep(PATTERN)
        return :none if lines.empty?

        # A line added by hand can contain `$(brew --repository)`, so compare only the tap and below.
        path = @script.to_s.split("/").last(4).join("/")
        return :current if lines.all? { |line| line.include?("/#{path}") }

        :stale
      end

      # Both write in place rather than replacing the file, as a profile is often a symlink.
      def add
        lines = content.lines
        lines[-1] = "#{lines.last.chomp}\n" if lines.any?
        position = lines.index { |line| line.match?(PATTERN) } || lines.length
        lines = lines.grep_v(PATTERN)
        File.write(@profile, lines.insert(position, "#{line}\n").join)
      end

      def remove
        File.write(@profile, content.lines.grep_v(PATTERN).join)
      end

      private

      def content = File.exist?(@profile) ? File.read(@profile) : ""
    end
  end
end
