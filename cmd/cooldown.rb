# typed: strict
# frozen_string_literal: true

require "abstract_command"

module Homebrew
  module Cmd
    class Cooldown < AbstractCommand
      ACTIONS = %w[outdated upgrade install reinstall stats config alias unalias].freeze
      DEFAULT_DAYS = 90

      cmd_args do
        usage_banner <<~EOS
          `cooldown` <subcommand> [<options>] [<formula>|<cask> ...]

          Install and upgrade packages only once their current version has been available in Homebrew for
          a minimum time. Upgrades that are proven to fix a CVE in an installed formula do not wait.

          `brew cooldown outdated` [<formula>|<cask> ...]:
          Show outdated packages, the age of their new version and whether they can be upgraded. In pipes and
          files, and with `--json` or `--quiet`, print the same as `brew outdated`.

          `brew cooldown upgrade` [<formula>|<cask> ...]:
          Upgrade the packages that can be upgraded.

          `brew cooldown install` <formula>|<cask> [...]:
          Install packages, unless they or their dependencies are too new.

          `brew cooldown reinstall` <formula>|<cask> [...]:
          Reinstall packages, unless they or their dependencies are too new.

          `brew cooldown stats` [<formula>|<cask> ...]:
          Show which installed packages get new versions so often that the cooldown rarely ends. Add e.g.
          `--hours=12` to see what another cooldown would change.

          `brew cooldown config`:
          Show all cooldown rules.

          `brew cooldown config set` [`--formula`|`--cask`] <formula>|<cask>|`default` <time>:
          Set the cooldown of a package, or of all others, to e.g. `12h` or `2d`.

          `brew cooldown config unset` [`--formula`|`--cask`] <formula>|<cask>|`default`:
          Remove this rule.

          `brew cooldown alias`:
          Make `brew install`, `brew reinstall`, `brew upgrade` and `brew outdated` in your shell use the
          cooldown, by adding a line to your shell profile. To skip the cooldown once, run e.g. `command brew install`.

          `brew cooldown unalias`:
          Remove that line from your shell profile.

          Other options are those of `brew install`, `brew reinstall`, `brew upgrade` or `brew outdated` and
          are passed on to it. For a list, run e.g.
          `command brew install --help`.
        EOS
        flag   "--hours=",
               description: "Minimum age of a version in hours for all packages, in place of the configured rules. " \
                            "With `stats`, compare the rules with this cooldown."
        flag   "--days=",
               description: "With `stats`, look at this many past days. Defaults to #{DEFAULT_DAYS}."
        switch "-n", "--dry-run",
               description: "Show what would be done without installing anything."
        comma_array "--exclude",
                    description: "Leave out these comma-separated packages."
        comma_array "--ignore-cooldown",
                    description: "Do not wait for these comma-separated packages. " \
                                 "Name dependencies too if they should not wait."
        switch "--json",
               description: "Print the result as JSON."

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
        raise UsageError, "Unknown subcommand: #{action}. Use one of: #{ACTIONS.join(", ")}." unless
          ACTIONS.include?(action)
        raise UsageError, "`--days` only works with `brew cooldown stats`." if args.days && action != "stats"
        return change_alias(action) if %w[alias unalias].include?(action)

        require_relative "../lib/cooldown/app"
        require_relative "../lib/cooldown/config_file"
        require_relative "../lib/cooldown/homebrew/brew_command"
        return config if action == "config"

        list_outdated if action == "outdated" && (args.json? || !$stdout.tty?)
        command = ::Homebrew::Cooldown::BrewCommand.new(action, @brew_argv)
        list_outdated if action == "outdated" && command.list?
        rules = self.rules
        return stats(command, rules) if action == "stats"

        update_once
        dry_run = args.dry_run? || command.dry_run?
        # `brew install` does the same before it loads the named packages.
        command.prepare_taps(action) if !dry_run && action != "outdated"
        app = app(command, rules, dry_run:)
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

      sig { returns(::Homebrew::Cooldown::ConfigFile) }
      def config_file
        ::Homebrew::Cooldown::ConfigFile.new("#{ENV.fetch("HOMEBREW_USER_CONFIG_HOME")}/cooldown.yml")
      end

      sig { returns(::Homebrew::Cooldown::Rules) }
      def rules
        option, environment = [args.hours, ENV["HOMEBREW_COOLDOWN_HOURS"].presence].map do |value|
          next if value.nil?
          raise UsageError, "The minimum age must be a whole number of hours, not #{value.inspect}." unless
            value.match?(/\A\d+\z/)

          value.to_i
        end
        file = config_file.read
        ::Homebrew::Cooldown::Rules.new(option:, environment:, default: file.fetch(:default),
                                        formulae: file.fetch(:formula), casks: file.fetch(:cask))
      rescue ::Homebrew::Cooldown::ConfigFile::Error => e
        odie e.message
      end

      sig { params(command: ::Homebrew::Cooldown::BrewCommand, rules: ::Homebrew::Cooldown::Rules).void }
      def stats(command, rules)
        others = command.options.values.flatten - ::Homebrew::Cooldown::Arguments::GLOBAL
        raise UsageError, "`brew cooldown stats` does not take #{others.join(", ")}." if others.any?

        days = args.days || DEFAULT_DAYS.to_s
        raise UsageError, "`--days` must be a whole number from 7 to 365." unless
          days.match?(/\A(?:[7-9]|[1-9]\d|[12]\d\d|3[0-5]\d|36[0-5])\z/)

        require_relative "../lib/cooldown/homebrew/github_client"
        require_relative "../lib/cooldown/homebrew/planner"
        require_relative "../lib/cooldown/homebrew/tap_git"
        require_relative "../lib/cooldown/release_history"
        require_relative "../lib/cooldown/stats"
        client = ::Homebrew::Cooldown::GitHubClient.new
        odie "This needs a GitHub token. Run `gh auth login` or set `HOMEBREW_GITHUB_API_TOKEN`." unless
          client.authenticated?

        packages = ::Homebrew::Cooldown::Planner.new(command.args).packages
        $stderr.puts "Reading the history of #{packages.length} packages..." if packages.length > 5
        now = Time.now
        starts = ::Homebrew::Cooldown::ReleaseHistory.new(client, ::Homebrew::Cooldown::TapGit.new)
                                                     .load(packages, from: now - (days.to_i * 24 * 3600))
        result = ::Homebrew::Cooldown::Stats.new(starts, rules: rules.configured, days: days.to_i, now:,
                                                         trial: args.hours&.to_i, all: command.names.any?,
                                                         style: style($stdout))
        puts(args.json? ? result.json : result.text)
      end

      sig { void }
      def config
        require_relative "../lib/cooldown/homebrew/config_command"
        command = ::Homebrew::Cooldown::ConfigCommand.new(
          file: config_file, rules:, dry_run: args.dry_run?, json: args.json?, style: style($stdout),
        )
        puts command.run(@brew_argv)
      rescue ::Homebrew::Cooldown::ConfigFile::Error => e
        odie e.message
      end

      # Leaves lists for pipes, scripts and `--json` to `brew outdated`, so that they are the same. It does
      # not know the options about the cooldown, so with these the decisions are printed instead.
      sig { void }
      def list_outdated
        json = @brew_argv.any? { |argument| argument.start_with?("--json=") }
        if args.hours || args.exclude || args.ignore_cooldown
          raise UsageError, "`--json=v2` does not work with options about the cooldown. Use `--json`." if json

          return
        end

        # `--json` without a version was read as an option of `brew cooldown`.
        arguments = @brew_argv
        arguments = ["--json", *arguments] if args.json? && !json
        exec HOMEBREW_BREW_FILE.to_s, "outdated", *arguments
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
        params(command: ::Homebrew::Cooldown::BrewCommand, rules: ::Homebrew::Cooldown::Rules, dry_run: T::Boolean)
          .returns(::Homebrew::Cooldown::App)
      }
      def app(command, rules, dry_run:)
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
          planner: ::Homebrew::Cooldown::Planner.new(command.args, outdated: -> { command.outdated }),
          ages:, cves: ::Homebrew::Cooldown::CveChecker.new, out: $stdout, err: $stderr,
          brew: lambda { |environment, arguments|
            environment = { "HOMEBREW_NO_AUTO_UPDATE" => "1", **environment }
            system(environment, HOMEBREW_BREW_FILE.to_s, *arguments, out: (json ? :err : :out)) == true
          },
          rules:, dry_run:, json:, options: command.options,
          ignored: args.ignore_cooldown || [], excluded: args.exclude || [],
          out_style: style($stdout), err_style: style($stderr),
          out_width: (Tty.width if $stdout.tty?)
        )
      end
    end
  end
end
