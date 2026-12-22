# typed: strict
# frozen_string_literal: true

require "abstract_command"

module Homebrew
  module Cmd
    class Cooldown < AbstractCommand
      DEFAULT_HOURS = 48

      cmd_args do
        usage_banner <<~EOS
          `cooldown` <subcommand> [<options>] [<formula>|<cask> ...]

          Install and upgrade packages only once their current version has been available in Homebrew for
          a minimum time. Upgrades that are proven to fix a CVE in an installed formula do not wait.

          `brew cooldown outdated` [<formula>|<cask> ...]:
          Show outdated packages, the age of their new version and whether they can be upgraded.

          `brew cooldown upgrade` [<formula>|<cask> ...]:
          Upgrade the packages that can be upgraded.

          `brew cooldown install` <formula>|<cask> [...]:
          Install packages, unless they or their dependencies are too new.

          `brew cooldown reinstall` <formula>|<cask> [...]:
          Reinstall packages, unless they or their dependencies are too new.

          `brew cooldown alias`:
          Make `brew install`, `brew reinstall` and `brew upgrade` in your shell use the cooldown, by adding
          a line to your shell profile. To skip the cooldown once, run e.g. `command brew install`.

          `brew cooldown unalias`:
          Remove that line from your shell profile.

          Other options are those of `brew install`, `brew reinstall` or `brew upgrade` and are passed on
          to it. `brew cooldown outdated` takes the options of `brew upgrade`. For a list, run e.g.
          `command brew install --help`.
        EOS
        flag   "--hours=",
               description: "Minimum age of a version in hours. " \
                            "Defaults to `$HOMEBREW_COOLDOWN_HOURS` or #{DEFAULT_HOURS}."
        switch "-n", "--dry-run",
               description: "Show what would be done without installing anything."
        comma_array "--exclude",
                    description: "Leave out these comma-separated packages."
        comma_array "--ignore-cooldown",
                    description: "Do not wait for these comma-separated packages. " \
                                 "Name dependencies too if they should not wait."
        switch "--json",
               description: "Print decisions as JSON."

        named_args min: 1
      end

      # Reads the options of `brew cooldown`. Those of the `brew` command follow in `run`.
      T::Sig::WithoutRuntime.sig { params(argv: T::Array[String], formula: T.nilable(Formula)).void }
      def initialize(argv = ARGV.freeze, formula: nil)
        require_relative "../lib/cooldown/arguments"
        own, @brew_argv = ::Homebrew::Cooldown::Arguments.split(argv)
        super(own, formula:)
      end

      sig { override.void }
      def run
        action = args.named.to_a.fetch(0)
        return change_alias(action) if %w[alias unalias].include?(action)

        require_relative "../lib/cooldown/app"
        unless ::Homebrew::Cooldown::App::ACTIONS.include?(action)
          raise UsageError,
                "Unknown subcommand: #{action}. Use one of: " \
                "#{[*::Homebrew::Cooldown::App::ACTIONS, "alias", "unalias"].join(", ")}."
        end
        require_relative "../lib/cooldown/homebrew/brew_command"
        command = ::Homebrew::Cooldown::BrewCommand.new(action, @brew_argv)
        minimum_age = hours
        update_once
        dry_run = args.dry_run? || command.dry_run?
        # `brew install` does the same before it loads the named packages.
        command.prepare_taps(action) if !dry_run && action != "outdated"
        app = app(command, minimum_age, dry_run:)
        # Homebrew reports progress on standard output while planning. Keep that for the result.
        output = $stdout
        begin
          $stdout = $stderr
          Homebrew.failed = true unless app.run(action, command.names)
        ensure
          $stdout = output
        end
      end

      private

      sig { params(stream: IO).returns(::Homebrew::Cooldown::Style) }
      def style(stream)
        enabled = T.let(false, T::Boolean)
        Tty.with(stream) { enabled = Tty.color? }
        ::Homebrew::Cooldown::Style.new(enabled:)
      end

      sig { params(action: String).void }
      def change_alias(action)
        raise UsageError, "`brew cooldown #{action}` takes no other arguments." if
          (@brew_argv - ::Homebrew::Cooldown::Arguments::GLOBAL).any?

        shell = Utils::Shell.preferred
        raise UsageError, "The alias only supports zsh and bash." if [:zsh, :bash].exclude?(shell)

        require_relative "../lib/cooldown/shell_alias"
        # The path in Homebrew's directory for taps, which stays valid if the tap is a symlink.
        tap = Commands.external_ruby_v2_cmd_path("cooldown")&.dirname&.parent
        raise UsageError, "`brew cooldown` is not in a tap." unless tap

        profile = File.expand_path(Utils::Shell.profile)
        shell_alias = ::Homebrew::Cooldown::ShellAlias.new(profile:, script: tap/"shell/brew-cooldown.sh")
        adding = action == "alias"
        state = shell_alias.state
        if state == (adding ? :current : :none)
          status = adding ? "already" : "not"
          puts "Nothing to do: the alias is #{status} in #{profile}."
          return
        end

        puts "The alias in #{profile} loads another tap and will be replaced." if adding && state == :stale

        if args.dry_run?
          puts(adding ? "Would add to #{profile}:\n  #{shell_alias.line}" : "Would remove the alias from #{profile}.")
        elsif adding
          shell_alias.add
          puts "Added to #{profile}:\n  #{shell_alias.line}", "Open a new terminal to use it."
        else
          shell_alias.remove
          puts "Removed the alias from #{profile}.", "Open terminals keep it until you run `unset -f brew`."
        end
      end

      sig { returns(Integer) }
      def hours
        value = args.hours || ENV["HOMEBREW_COOLDOWN_HOURS"].presence || DEFAULT_HOURS.to_s
        raise UsageError, "The minimum age must be a whole number of hours, not #{value.inspect}." unless
          value.match?(/\A\d+\z/)

        value.to_i
      end

      # Update first and then freeze the package definitions, so that what was checked is what gets
      # installed. A new process is needed to load the updated definitions.
      sig { void }
      def update_once
        ENV.delete("HOMEBREW_FORCE_API_AUTO_UPDATE")
        return if Homebrew::EnvConfig.no_auto_update?

        opoo "`brew update` failed; continuing with the current definitions." unless
          system(HOMEBREW_BREW_FILE.to_s, "update", out: :err)
        ENV["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        exec HOMEBREW_BREW_FILE.to_s, "cooldown", *ARGV
      end

      sig {
        params(command: ::Homebrew::Cooldown::BrewCommand, minimum_age: Integer, dry_run: T::Boolean)
          .returns(::Homebrew::Cooldown::App)
      }
      def app(command, minimum_age, dry_run:)
        require_relative "../lib/cooldown/homebrew/cve_checker"
        require_relative "../lib/cooldown/homebrew/github_client"
        require_relative "../lib/cooldown/homebrew/planner"
        require_relative "../lib/cooldown/homebrew/tap_git"

        client = ::Homebrew::Cooldown::GitHubClient.new
        ages = ::Homebrew::Cooldown::Ages.new(
          cache:  ::Homebrew::Cooldown::Cache.new(HOMEBREW_CACHE/"cooldown/ages.json"),
          github: ::Homebrew::Cooldown::GitHubHistory.new(client),
          taps:   ::Homebrew::Cooldown::TapHistory.new(client, ::Homebrew::Cooldown::TapGit.new),
        )
        json = args.json?
        ::Homebrew::Cooldown::App.new(
          planner: ::Homebrew::Cooldown::Planner.new(command.args),
          ages:, cves: ::Homebrew::Cooldown::CveChecker.new, out: $stdout, err: $stderr,
          brew: lambda { |environment, arguments|
            environment = { "HOMEBREW_NO_AUTO_UPDATE" => "1", **environment }
            system(environment, HOMEBREW_BREW_FILE.to_s, *arguments, out: (json ? :err : :out)) == true
          },
          hours: minimum_age, dry_run:, json:, options: command.options,
          ignored: args.ignore_cooldown || [], excluded: args.exclude || [],
          out_style: style($stdout), err_style: style($stderr)
        )
      end
    end
  end
end
