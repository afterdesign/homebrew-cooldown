# typed: true
# frozen_string_literal: true

require_relative "style"

module Homebrew
  module Cooldown
    # Aligned text columns with bold headers and package names.
    module Table
      # `colors` has the colour of one column for each row, or nil.
      def self.lines(headers, rows, style:, colored: nil, colors: [])
        all = [headers, *rows].map { |row| row.map(&:to_s) }
        widths = headers.each_index.map { |index| all.map { |row| row.fetch(index).length }.max }
        widths[-1] = 0
        header, *lines = all.map do |row|
          row.each_with_index.map { |cell, index| cell.ljust(widths.fetch(index)) }
        end
        lines.each_with_index do |cells, index|
          cells[0] = style.apply(:bold, cells.fetch(0))
          cells[colored] = style.apply(colors.fetch(index), cells.fetch(colored)) if colored && colors[index]
        end
        [style.apply(:bold, header.join("  ")), *lines.map { |cells| cells.join("  ") }]
      end
    end
  end
end
