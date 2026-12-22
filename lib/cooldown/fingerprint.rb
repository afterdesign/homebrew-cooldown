# typed: true
# frozen_string_literal: true

module Homebrew
  module Cooldown
    # Extracts the parts of a formula or cask that decide which upstream artifact is installed.
    #
    # The source is treated as text and never evaluated. Changes outside these parts (bottles,
    # descriptions, tests) keep the fingerprint. Anything ambiguous changes it, which restarts the
    # cooldown instead of skipping it.
    module Fingerprint
      IGNORED_BLOCK = /\A(\s*)(?:bottle|livecheck|head|test)\s+do\b/
      FORMULA_STANZA = /\A(?:url|version|sha256|revision|version_scheme|patch)\s+(?!=)\S/
      CASK_STANZA = /\A(?:url|version|sha256|arch)\s+(?!=)\S/

      def self.for(source, kind)
        code, data = source.split(/^__END__$/, 2)
        stanza = FORMULA_STANZA
        stanza = CASK_STANZA if kind == :cask
        parts = []
        block_end = nil
        continued = false

        code.to_s.each_line(chomp: true) do |line|
          if block_end
            block_end = nil if line.rstrip == block_end
            next
          end
          if (block = line.match(IGNORED_BLOCK))
            block_end = "#{block[1]}end"
            continued = false
            next
          end

          text = line.strip
          next if text.empty? || text.start_with?("#")

          if continued || text.match?(stanza)
            parts << text.squeeze(" ")
            continued = text.end_with?(",", "\\")
          end
        end

        parts << data.strip if data
        parts
      end
    end
  end
end
