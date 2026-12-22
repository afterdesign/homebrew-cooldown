# typed: true
# frozen_string_literal: true

require "utils/github/api"
require "utils/curl"
require_relative "../model"

module Homebrew
  module Cooldown
    # GitHub access with Homebrew's client and credentials. Raises only Unknown.
    class GitHubClient
      def authenticated? = GitHub::API.credentials.present?

      def graphql(query) = request { GitHub::API.open_graphql(query) }

      def rest(path) = request { GitHub::API.open_rest("#{GitHub::API_URL}/#{path}") }

      def raw(repository, sha, path)
        url = "https://raw.githubusercontent.com/#{repository}/#{sha}/#{path}"
        request do
          result = ::Utils::Curl.curl_output("--fail", "--location", "--silent", url)
          raise Unknown, "could not download #{url}" unless result.success?

          result.stdout
        end
      end

      private

      def request
        raise Unknown, "`HOMEBREW_NO_GITHUB_API` is set" if Homebrew::EnvConfig.no_github_api?
        raise @limit if @limit

        yield
      rescue GitHub::API::RateLimitExceededError => e
        reset = Time.at(e.reset).strftime("%H:%M")
        @limit = Unknown.new("GitHub rate limit exceeded until #{reset}")
        raise @limit
      rescue GitHub::API::Error, ErrorDuringExecution, SystemCallError => e
        # Without an answer from GitHub, the message is curl's progress meter.
        message = e.message[/curl: \(\d+\).*/] || Format.error(e)
        message = "no valid response" if message.start_with?("curl failed!")
        raise Unknown, "GitHub request failed (#{message})"
      end
    end
  end
end
