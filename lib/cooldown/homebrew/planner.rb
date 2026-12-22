# typed: true
# frozen_string_literal: true

require "cask/caskroom"
require "cask/upgrade"
require "cask_dependent"
require "cli/named_args"
require "formula"
require "install"
require "upgrade"
require_relative "../model"

module Homebrew
  module Cooldown
    # Works out what Homebrew would install, using the same code that installs it.
    class Planner
      # Tools that Homebrew installs to unpack a cask, by file extension or `container type:`.
      UNPACKERS = {
        "7z" => "p7zip", "7zip" => "p7zip", "p7zip" => "p7zip", "cab" => "cabextract", "lha" => "lha",
        "lz" => "lzip", "lzip" => "lzip", "lzma" => "xz", "rar" => "libarchive", "xz" => "xz",
        "zst" => "zstd", "zstd" => "zstd", "generic_unar" => "unar"
      }.freeze

      def initialize(args, greedy: false)
        @args = args
        @greedy = greedy
      end

      def plan(action, names)
        items = names.any? ? named(action, names) : outdated
        items.map { |item| item.is_a?(Formula) ? formula_plan(item) : cask_plan(item) }
      end

      def formula_plan(formula)
        target = formula.latest_formula
        package = package(target, source: formula)
        package.name = formula.full_name
        package.installed = formula.installed_kegs.map { |keg| keg.version.to_s }
        dependents = dependents(target)
        dependencies = [target, *dependents].flat_map { |item| formula_dependencies(item) }.uniq(&:full_name)
        package.dependents = dependents.map { |item| package(item) }
        package.dependencies = (dependencies - [target, *dependents]).map { |item| package(item) }
        package
      rescue => e
        failed(formula, e)
      end

      def cask_plan(cask)
        package = package(cask)
        casks = ::Utils::TopologicalHash.graph_package_dependencies([cask]).tsort.grep(Cask::Cask).reject do |item|
          item.full_name != cask.full_name && item.installed?
        end
        formulae = casks.flat_map do |item|
          dependencies = CaskDependent.new(item).deps.map(&:to_formula)
          type = item.container&.type&.to_s || item.url.to_s[/\.(\w+)(?:[?#].*)?\z/, 1]
          unpacker = UNPACKERS[type.to_s.downcase]
          dependencies << Formula[unpacker] if unpacker
          dependencies.reject { |formula| formula.any_version_installed? && formula.optlinked? }
        end
        formulae += formulae.flat_map { |formula| formula_dependencies(formula) }
        dependencies = casks.reject { |item| item.full_name == cask.full_name } + formulae
        package.dependencies = dependencies.uniq(&:full_name).map { |item| package(item) }
        package
      rescue => e
        failed(cask, e)
      end

      private

      def outdated
        only = @args.only_formula_or_cask
        formulae = []
        formulae = Formula.installed.select { |formula| formula.outdated? && !formula.pinned? } if only != :cask
        return formulae.sort if only == :formula

        greedy_casks = Cask::Upgrade.greedy_casks
        casks = Cask::Caskroom.casks.select do |cask|
          !cask.pinned? && cask.outdated?(greedy: @greedy || greedy_casks.include?(cask.token))
        end
        formulae.sort + casks
      end

      def named(action, names)
        method = :resolve
        method = :bottle if action == "install"
        items = CLI::NamedArgs.new(*names, parent: @args).to_formulae_and_casks(method:)
        return items if action == "reinstall"

        items.select do |item|
          installed = item.is_a?(Formula) ? item.any_version_installed? : item.installed?
          if !installed
            next true if action == "install"

            Utils::Output.ofail "#{item.full_name} is not installed"
          elsif item.pinned?
            Utils::Output.ofail "#{item.full_name} is pinned"
          elsif (item.is_a?(Formula) && item.outdated?) || (item.is_a?(Cask::Cask) && item.outdated?(greedy: true))
            next true
          else
            Utils::Output.opoo "#{item.full_name} is already up to date"
          end
          false
        end
      end

      # A plan that cannot be computed cannot be checked, so it is held.
      def failed(item, error)
        package = package(item)
        package.error = "could not work out what would be installed (#{Format.error(error)})"
        package
      end

      def package(item, source: item)
        common = { name: item.full_name, tap_name: item.tap&.name, path: item.ruby_source_path, source: }
        checksum = item.ruby_source_checksum
        if item.is_a?(Formula)
          Package.new(**common, kind: :formula, version: item.pkg_version.to_s, checksum: checksum&.hexdigest,
                                installed: item.installed_kegs.map { |keg| keg.version.to_s }, latest: false)
        else
          Package.new(**common, kind: :cask, version: item.version.to_s, checksum: checksum[:sha256],
                                installed: [item.installed_version].compact, latest: item.version&.latest?)
        end
      end

      def dependents(formula)
        Upgrade.dependants([formula], flags: [], dry_run: true, quiet: true).upgradeable
      end

      def formula_dependencies(formula)
        installers = if formula.any_version_installed?
          Upgrade.formula_installers([formula], flags: [], dry_run: true, quiet: true)
        else
          Install.formula_installers([formula], dry_run: true, quiet: true)
        end
        raise "Homebrew cannot install #{formula.full_name}" if installers.empty?

        installers.flat_map { |installer| installer.compute_dependencies.map(&:to_formula) }
      end
    end
  end
end
