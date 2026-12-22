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

          For other options of these commands, run them without the cooldown, e.g. `command brew install`.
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
        switch "--formula", "--formulae",
               description: "Only consider formulae."
        switch "--cask", "--casks",
               description: "Only consider casks."
        switch "-g", "--greedy",
               description: "Also consider casks with `auto_updates true` or `version :latest`.",
               env:         :upgrade_greedy

        conflicts "--formula", "--cask"

        named_args min: 1
      end

      sig { override.void }
      def run
        action, *names = args.named.to_a
        require_relative "../lib/cooldown/app"
        unless ::Homebrew::Cooldown::App::ACTIONS.include?(action)
          raise UsageError,
                "Unknown subcommand: #{action}. Use one of: #{::Homebrew::Cooldown::App::ACTIONS.join(", ")}."
        end
        raise UsageError, "`brew cooldown #{action}` needs a formula or cask." if
          %w[install reinstall].include?(action) && names.empty?

        minimum_age = hours
        update_once
        app = app(minimum_age)
        # Homebrew reports progress on standard output while planning. Keep that for the result.
        output = $stdout
        begin
          $stdout = $stderr
          Homebrew.failed = true unless app.run(action, names)
        ensure
          $stdout = output
        end
      end

      private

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

      sig { params(minimum_age: Integer).returns(::Homebrew::Cooldown::App) }
      def app(minimum_age)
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
          planner: ::Homebrew::Cooldown::Planner.new(args, greedy: args.greedy?),
          ages:, cves: ::Homebrew::Cooldown::CveChecker.new, out: $stdout, err: $stderr,
          brew: lambda { |environment, arguments|
            environment = { "HOMEBREW_NO_AUTO_UPDATE" => "1", **environment }
            system(environment, HOMEBREW_BREW_FILE.to_s, *arguments, out: (json ? :err : :out)) == true
          },
          hours: minimum_age, dry_run: args.dry_run?, json:,
          ignored: args.ignore_cooldown || [], excluded: args.exclude || []
        )
      end
    end
  end
end
