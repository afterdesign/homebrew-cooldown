# typed: true
# frozen_string_literal: true

require "utils/github/patch_inclusion"
require "vulns"
require_relative "../cves"

module Homebrew
  module Cooldown
    # Looks up the CVEs of an installed formula with the scanner behind `brew vulns`.
    class CveChecker
      def call(package)
        formula = package.source
        results = Vulns::Scanner.new([formula]).scan
        if results.skipped_formulae.any? || results.outdated_without_sbom.any?
          return CveResult.new(fixed: [], remaining: [], note: "installed version cannot be checked for CVEs")
        end

        vulnerabilities = results.findings.flat_map(&:open)
        Cves.assess(vulnerabilities, target: target(formula.latest_formula), installed_recipe: recipe(formula),
                    inclusion: @inclusion ||= GitHub::PatchInclusion.new)
      rescue Vulns::OSV::Error, GitHub::API::Error, ErrorDuringExecution => e
        CveResult.new(fixed: [], remaining: [], note: "CVE check failed (#{Format.error(e)})")
      end

      private

      def target(formula)
        stable = formula.stable
        url = stable&.url
        FixTarget.new(
          version:      formula.version.to_s,
          tag:          Vulns::Identify.tag(url) || stable&.specs&.[](:tag),
          revision:     stable&.specs&.[](:revision),
          repo_url:     Vulns::Scanner.target_repo_url(url, formula.head&.url, formula.homepage),
          resolved_ids: Vulns::Scanner.resolved_ids(formula.serialized_patches),
        )
      end

      def recipe(formula)
        prefix = formula.any_installed_prefix
        return unless prefix

        prefix.glob(".brew/*.rb").map(&:read).join("\n")
      end
    end
  end
end
