# typed: true
# frozen_string_literal: true

require "cask/caskroom"
require "cask/upgrade"
require "cask_dependent"
require "cli/named_args"
require "context"
require "formula"
require "install"
require "upgrade"
require_relative "../model"

module Homebrew
  module Cooldown
    # Works out what Homebrew would install, using the same code that installs it.
    class Planner
      include Context

      # Tools that Homebrew installs to unpack a cask, by file extension or `container type:`.
      UNPACKERS = {
        "7z" => "p7zip", "7zip" => "p7zip", "p7zip" => "p7zip", "cab" => "cabextract", "lha" => "lha",
        "lz" => "lzip", "lzip" => "lzip", "lzma" => "xz", "rar" => "libarchive", "xz" => "xz",
        "zst" => "zstd", "zstd" => "zstd", "generic_unar" => "unar"
      }.freeze

      # Options that change which dependencies are needed or how they are installed.
      INSTALLER_OPTIONS = [:force_bottle?, :interactive?, :debug_symbols?, :force?, :overwrite?].freeze
      INSTALL_ONLY_OPTIONS = [:build_bottle?, :bottle_arch, :cc, :git?].freeze

      # `args` are those of the `brew` command. `outdated` returns the packages for that action.
      def initialize(args, outdated: nil)
        @args = args
        @outdated = outdated
      end

      def plan(action, names)
        @action = action
        items = if action == "outdated"
          @outdated.call
        elsif names.any?
          named(action)
        else
          outdated
        end
        # Hides the downloads of small files that list the dependencies of a bottle.
        with_context(quiet: !verbose?) do
          items.map { |item| item.is_a?(Formula) ? formula_plan(item) : cask_plan(item) }
        end
      end

      # The named or all installed packages, without anything they need.
      def packages
        items = @args.named.to_formulae_and_casks if @args.named.any?
        items ||= installed
        items.map { |item| package(item) }
      end

      def installed
        only = @args.only_formula_or_cask
        items = []
        items += Formula.installed.sort if only != :cask
        items += Cask::Caskroom.casks if only != :formula
        items
      end

      def formula_plan(formula)
        raise "it is not from a tap; use `command brew`" unless formula.tap

        target = formula.latest_formula
        package = package(target, source: formula)
        package.name = formula.full_name
        package.installed = formula.installed_kegs.map { |keg| keg.version.to_s }
        dependents = dependents(target)
        dependencies = dependents.flat_map { |item| formula_dependencies(item) }
        dependencies += target_dependencies(target)
        dependencies = dependencies.uniq(&:full_name)
        package.dependents = dependents.map { |item| package(item) }
        package.dependencies = (dependencies - [target, *dependents]).map { |item| package(item) }
        package
      rescue => e
        failed(formula, e)
      end

      def cask_plan(cask)
        raise "it is not from a tap; use `command brew`" unless cask.tap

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
        only = :formula if option(:vulnerable?)
        formulae = []
        formulae = Formula.installed.select { |item| outdated?(item) && !item.pinned? } if only != :cask
        return formulae.sort if only == :formula

        greedy_casks = Cask::Upgrade.greedy_casks
        casks = Cask::Caskroom.casks.select do |cask|
          !cask.pinned? && outdated?(cask, greedy: option(:greedy?) || greedy_casks.include?(cask.token))
        end
        formulae.sort + casks
      end

      def option(name) = (@args.public_send(name) if @args.respond_to?(name))

      def outdated?(item, greedy: true)
        minimum_version = option(:minimum_version)
        return item.outdated?(fetch_head: option(:fetch_HEAD?) || false, minimum_version:) if item.is_a?(Formula)

        item.outdated?(greedy:, greedy_latest: option(:greedy_latest?) || false,
                       greedy_auto_updates: option(:greedy_auto_updates?) || false, minimum_version:)
      end

      def named(action)
        method = :resolve
        method = :bottle if action == "install"
        items = @args.named.to_formulae_and_casks(method:)
        return items if action == "reinstall"
        raise UsageError, "`--vulnerable` only supports formulae." if option(:vulnerable?) && !items.all?(Formula)

        items.select do |item|
          if action == "install" && item.is_a?(Formula)
            # Homebrew also explains why there is nothing to install.
            next Install.install_formula?(item, head: @args.HEAD?, fetch_head: @args.fetch_HEAD?,
                                                only_dependencies: @args.only_dependencies?, force: @args.force?,
                                                skip_link: @args.skip_link?, overwrite: @args.overwrite?,
                                                dry_run: true)
          end

          installed = item.is_a?(Formula) ? item.any_version_installed? : item.installed?
          if !installed
            next true if action == "install"

            Utils::Output.ofail "#{item.full_name} is not installed"
          elsif item.pinned?
            Utils::Output.ofail "#{item.full_name} is pinned"
          elsif outdated?(item)
            next true
          else
            Utils::Output.opoo "#{item.full_name} does not need an upgrade"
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
        common = { name: item.full_name, tap_name: item.tap&.name, path: item.ruby_source_path, source:,
                   pinned: (source.pinned_version.to_s if source.pinned?) }
        checksum = item.ruby_source_checksum
        if item.is_a?(Formula)
          Package.new(**common, kind: :formula, version: item.pkg_version.to_s, checksum: checksum&.hexdigest,
                                installed: item.installed_kegs.map { |keg| keg.version.to_s }, latest: item.head?)
        else
          Package.new(**common, kind: :cask, version: item.version.to_s, checksum: checksum[:sha256],
                                installed: [item.installed_version].compact, latest: item.version&.latest?)
        end
      end

      def dependents(formula)
        Upgrade.dependants([formula], flags: [], dry_run: true, quiet: true).upgradeable
      end

      # The dependencies of a formula to install with the given options.
      def target_dependencies(formula)
        return [] if option(:ignore_dependencies?)

        names = INSTALLER_OPTIONS
        names += INSTALL_ONLY_OPTIONS if @action == "install"
        options = names.to_h { |name| [name.to_s.delete_suffix("?").to_sym, option(name)] }.compact
        from_source = option(:build_from_source?) || option(:HEAD?) || option(:build_bottle?)
        options[:build_from_source_formulae] = from_source ? [formula.full_name] : []
        options[:include_test_formulae] = [formula.full_name] if option(:include_test?)
        options[:dry_run] = true
        options[:quiet] = true
        if @action == "install"
          compute([formula], Install.formula_installers([formula], only_deps: @args.only_dependencies?, **options))
        else
          compute([formula], Upgrade.formula_installers([formula], flags: @args.flags_only, **options))
        end
      end

      def formula_dependencies(formula)
        installers = if formula.any_version_installed?
          Upgrade.formula_installers([formula], flags: [], dry_run: true, quiet: true)
        else
          Install.formula_installers([formula], dry_run: true, quiet: true)
        end
        compute([formula], installers)
      end

      def compute(formulae, installers)
        raise "Homebrew cannot install #{formulae.join(", ")}" if installers.empty?

        installers.flat_map { |installer| installer.compute_dependencies.map(&:to_formula) }
      end
    end
  end
end
