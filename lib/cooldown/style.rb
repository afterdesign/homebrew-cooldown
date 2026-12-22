# typed: true
# frozen_string_literal: true

module Homebrew
  module Cooldown
    # Terminal colours, or plain text if they are not wanted.
    class Style
      CODES = { bold: 1, dim: 2, green: 32, yellow: 33 }.freeze

      def initialize(enabled: false)
        @enabled = enabled
      end

      def apply(name, text) = @enabled ? "\e[#{CODES.fetch(name)}m#{text}\e[0m" : text
    end
  end
end
