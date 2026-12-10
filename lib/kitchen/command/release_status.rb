# frozen_string_literal: true
# SPDX-License-Identifier: Apache-2.0

require_relative "../command"

module Kitchen
  module Command
    class ReleaseStatus < Base
      def call
        instances = parse_subcommand(args.first)
        die "Select exactly one instance to read release status" unless instances.size == 1

        instances.first.release_status(options.fetch(:artifact_id)).each { |line| shell.say(line) }
      end
    end
  end
end
