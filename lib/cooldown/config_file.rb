# typed: true
# frozen_string_literal: true

require "fileutils"
require "yaml"

module Homebrew
  module Cooldown
    # The user's cooldown rules in YAML:
    #
    #     default: 48h
    #     formulae:
    #       mise: 12h
    #     casks:
    #       codex: 1d
    #
    # Reading is strict. Anything unclear is an error, as a rule that is silently ignored could install
    # a version that is too new.
    class ConfigFile
      class Error < StandardError; end

      SECTIONS = { formula: "formulae", cask: "casks" }.freeze
      TIME = /\A(\d+)(h|d)\z/
      HEADER = <<~YAML
        # Rules of `brew cooldown`: how long a version must have been available before it is installed.
        # Times are in hours (12h) or days (2d). Packages from other taps need their full name.
        # Show all rules with `brew cooldown config`.
      YAML

      attr_reader :path

      def self.hours(text)
        match = TIME.match(text.to_s)
        raise Error, "a time must look like 12h or 2d, not #{text.inspect}" unless match

        match[1].to_i * { "h" => 1, "d" => 24 }.fetch(match[2])
      end

      def initialize(path)
        @path = path.to_s
      end

      def exist? = File.exist?(@path)

      # The default in hours or nil, and the hours for each formula and cask.
      def read = parse(content)

      # Returns the new content of the file. `kind` is nil for the default.
      def with(kind, name, time)
        expected = read
        hours = self.class.hours(time)
        if kind
          expected[kind][name] = hours
        else
          expected[:default] = hours
        end
        lines = content.lines
        lines = HEADER.lines if lines.empty?
        lines[-1] = "#{lines.last.chomp}\n"
        place(lines, kind, name, time)
        checked(lines, expected)
      end

      # Returns the new content of the file.
      def without(kind, name)
        expected = read
        if kind
          expected[kind].delete(name)
        else
          expected[:default] = nil
        end
        lines = content.lines
        index = find(lines, kind, name)
        lines.delete_at(index) if index
        checked(lines, expected)
      end

      # Writes in place rather than replacing the file, as it may be a symlink.
      def write(text)
        FileUtils.mkdir_p(File.dirname(@path))
        File.write(@path, text)
      end

      private

      def content
        File.read(@path)
      rescue Errno::ENOENT
        ""
      end

      # Changes single lines, so that comments and the order stay.
      def place(lines, kind, name, time)
        if (index = find(lines, kind, name))
          lines[index] = lines.fetch(index).sub(/(:\s*)[^\s#]+/) { "#{Regexp.last_match(1)}#{time}" }
        elsif kind.nil?
          position = lines.index { |line| line.match?(/\A[^#\s]/) } || lines.length
          lines.insert(position, "default: #{time}\n")
        elsif (index = section(lines, kind))
          indent = lines[index + 1].to_s[/\A +(?=[^\s#])/] || "  "
          lines.insert(index + 1, "#{indent}#{name}: #{time}\n")
        else
          lines.push("#{SECTIONS.fetch(kind)}:\n", "  #{name}: #{time}\n")
        end
      end

      def section(lines, kind) = lines.index { |line| line.match?(/\A#{SECTIONS.fetch(kind)}:\s*(?:#.*)?$/) }

      def find(lines, kind, name)
        key = /["']?#{Regexp.escape(name)}["']?:\s/
        return lines.index { |line| line.match?(/\A#{key}/) } unless kind

        start = section(lines, kind)
        return unless start

        stop = ((start + 1)...lines.length).find { |index| lines.fetch(index).match?(/\A[^#\s]/) } || lines.length
        ((start + 1)...stop).find { |index| lines.fetch(index).match?(/\A\s+#{key}/) }
      end

      # A file written in another YAML style could be changed wrongly, so compare the result.
      def checked(lines, expected)
        text = lines.join
        begin
          return text if parse(text) == expected
        rescue Error
          nil
        end
        raise Error, "#{@path} is laid out in a way that cannot be changed automatically; edit it by hand"
      end

      def parse(text)
        result = { default: nil, formula: {}, cask: {} }
        root = YAML.parse(text)
        return result unless root

        pairs(root.root, "the file").each do |key, node, position|
          if key == "default"
            result[:default] = time(node, key, position)
          elsif (kind = SECTIONS.key(key))
            next if empty?(node)

            pairs(node, key).each { |name, value, line| result[kind][name] = time(value, name, line) }
          else
            fail_at(position, "unknown key #{key.inspect}; use default, formulae or casks")
          end
        end
        result
      rescue Psych::SyntaxError => e
        raise Error, "#{@path}:#{e.line}: #{e.problem}"
      end

      # YAML itself lets the last of two equal keys win, and reads some plain words as other types.
      def pairs(node, name)
        return [] if empty?(node)

        fail_at(node, "#{name} must contain `name: value` lines") unless node.is_a?(Psych::Nodes::Mapping)
        seen = []
        node.children.each_slice(2).map do |key, value|
          fail_at(key, "#{name} has a key that is not a name") unless key.is_a?(Psych::Nodes::Scalar)
          fail_at(key, "#{key.value} is given twice") if seen.include?(key.value)
          seen << key.value
          [key.value, value, key]
        end
      end

      def empty?(node) = node.is_a?(Psych::Nodes::Scalar) && node.value.empty? && !node.quoted

      def time(node, name, position)
        fail_at(position, "#{name} needs a time such as 12h or 2d") unless node.is_a?(Psych::Nodes::Scalar)
        self.class.hours(node.value)
      rescue Error => e
        raise if e.message.start_with?(@path)

        fail_at(position, "#{name}: #{e.message}")
      end

      def fail_at(node, message)
        line = node.start_line + 1
        raise Error, "#{@path}:#{line}: #{message}"
      end
    end
  end
end
