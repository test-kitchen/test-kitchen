# frozen_string_literal: true
# SPDX-License-Identifier: Apache-2.0

require "json" unless defined?(JSON)
require_relative "../command"
require_relative "../release_report"

module Kitchen
  module Command
    class ReleaseStatus < Base
      def call
        previous_logger = Kitchen.logger
        Kitchen.logger = Kitchen::Logger.new(stdout: $stderr, level: previous_logger.level, colorize: false)
        @config = config.dup
        config.instance_logger = Kitchen.logger
        if options[:json]
          shell.say(JSON.generate(report))
        else
          ReleaseReport.lines(report).each { |line| shell.say(line) }
        end
      ensure
        Kitchen.logger = previous_logger if previous_logger
      end

      private

      def report
        instances = parse_subcommand(args.first)
        die "Select exactly one instance to read release status" unless instances.size == 1

        instances.first.release_status(options.fetch(:artifact_id))
      end
    end
  end
end
