# typed: true
# frozen_string_literal: true

require_relative "policy"

module Homebrew
  module Cooldown
    # The version Homebrew would install, as far as proving fixes is concerned.
    FixTarget = Struct.new(:version, :tag, :revision, :repo_url, :resolved_ids, keyword_init: true)

    # Decides which CVEs of the installed version are proven to be fixed in the new one.
    #
    # OSV returning nothing for a new version proves nothing: it also returns nothing for versions it
    # has never heard of. So each fix needs positive evidence.
    module Cves
      # `vulnerabilities` respond like Homebrew::Vulns::Vulnerability. `installed_recipe` is the formula
      # source stored with the installed keg. `inclusion` responds to `included_in_ref`.
      def self.assess(vulnerabilities, target:, installed_recipe:, inclusion:)
        fixed = []
        remaining = []
        vulnerabilities.each do |vulnerability|
          ids = vulnerability.cve_ids
          # Homebrew may have patched the installed version, which OSV cannot know.
          next if ids.empty? || vulnerability.identifiers.any? { |id| installed_recipe.to_s.include?(id) }

          if fixed?(vulnerability, target, inclusion)
            fixed.concat(ids)
          else
            remaining.concat(ids)
          end
        end
        CveResult.new(fixed: fixed.uniq.sort, remaining: (remaining - fixed).uniq.sort)
      end

      def self.fixed?(vulnerability, target, inclusion)
        return true if vulnerability.identifiers.any? { |id| target.resolved_ids.include?(id.upcase) }
        return false if vulnerability.lists_version?(*[target.version, target.tag].compact)

        fixed_range?(vulnerability, target) || fixed_commit?(vulnerability, target, inclusion)
      end
      private_class_method :fixed?

      def self.fixed_range?(vulnerability, target)
        entries = vulnerability.affected.select do |entry|
          ecosystem = entry.dig("package", "ecosystem")
          ecosystem.nil? || ecosystem == "GIT"
        end
        status = vulnerability.range_status_for_entries(entries, target.version)
        !status.nil? && status.fixed? && !status.fixed_in.nil?
      end
      private_class_method :fixed_range?

      def self.fixed_commit?(vulnerability, target, inclusion)
        repository = target.repo_url.to_s[%r{\Ahttps://github\.com/([\w.-]+/[\w.-]+)\z}, 1]
        ref = target.revision || (target.tag && "refs/tags/#{target.tag}")
        return false if repository.nil? || ref.nil?

        ranges = vulnerability.git_fix_commits(target.repo_url)
        ranges.any? && ranges.all? do |alternatives|
          alternatives.any? { |sha| inclusion.included_in_ref(repository, sha, ref:) }
        end
      end
      private_class_method :fixed_commit?
    end
  end
end
