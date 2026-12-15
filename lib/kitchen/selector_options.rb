# SPDX-License-Identifier: Apache-2.0

module Kitchen
  # Option definitions shared by the CLI and the lightweight completion query.
  # @api private
  module SelectorOptions
    ACTIONS = %i{create converge setup verify destroy}.freeze
    MAX_CONCURRENCY = 9999

    TEST_BASE_PATH = { test_base_path: { aliases: "-t", desc: "Set the base path of the tests" } }.freeze
    RUN = {
      run_id_file: { desc: "Write the invocation ID and start details as JSON to this path" },
      retain_runs: { type: :boolean, desc: "Keep the latest run and last failed run locally" },
      failure_guidance: { type: :boolean, hide: true, desc: "Print actionable failure guidance" },
    }.freeze
    COMMANDS = {
      list: {
        bare: { aliases: "-b", type: :boolean, desc: "List the name of each instance only, one per line" },
        json: { aliases: "-j", type: :boolean, desc: "Print data as JSON" },
        live: { type: :boolean, desc: "Include driver-reported live instance status" },
        probe: { type: :boolean, desc: "Probe transport connectivity in addition to driver status" },
        debug: { aliases: "-d", type: :boolean, desc: "[Deprecated] Please use `kitchen diagnose'" },
      },
      diagnose: {
        loader: { type: :boolean, desc: "Include data loader diagnostics" },
        plugins: { type: :boolean, desc: "Include plugin diagnostics" },
        instances: { type: :boolean, default: true, desc: "Include instances diagnostics" },
        all: { type: :boolean, desc: "Include all diagnostics" },
      },
      test: {
        destroy: { aliases: "-d", default: "passing", desc: "Destroy strategy to use after testing (passing, always, never)." },
        auto_init: { type: :boolean, default: false, desc: "Invoke init command if .kitchen.yml is missing" },
        debug: { aliases: "-D", type: :boolean, default: false, desc: "Run the converge and verify with debugging enabled." },
      },
      publish: {},
      release_status: {
        artifact_id: { required: true, desc: "Identifier of the published artifact" },
        json: { type: :boolean, desc: "Print the structured release report as JSON" },
      },
      login: {},
      logs: {
        level: { desc: "Minimum log level to print (debug, info, warn, error, fatal)" },
        session_id: { desc: "Only print logs for the given instance session id" },
        all_sessions: { type: :boolean, desc: "Print logs from all instance sessions; defaults to all instances" },
        run_id: { desc: "Select the events from one exact Kitchen invocation" },
        format: { default: "text", desc: "Output format (ndjson, text, brief)" },
        follow: { aliases: "-f", type: :boolean, desc: "Follow the structured log file" },
      },
      snapshot_export: {},
      doctor: {
        all: { aliases: "-a", desc: "Check all instances" },
        exact: { type: :boolean, hide: true, desc: "Check exactly one named instance, including live diagnostics" },
      },
      exec: { command: { aliases: "-c", desc: "execute via ssh" } },
    }.freeze

    def self.for(command)
      case command
      when *ACTIONS
        options = concurrency_options(command)
        if %i{converge verify}.include?(command)
          options[:debug] = { aliases: "-D", type: :boolean, default: false, desc: "Run the #{command} with debugging enabled." }
        end
        options[:fail_fast] = { aliases: "-f", type: :boolean, desc: "Fail immediately when errors occur in concurrency mode" }
        options.merge(TEST_BASE_PATH, logging, RUN)
      when :test
        concurrency_options(command).merge(COMMANDS.fetch(command), TEST_BASE_PATH, logging, RUN)
      when :build
        TEST_BASE_PATH.merge(logging)
      when :diagnose
        COMMANDS.fetch(command).merge(logging, TEST_BASE_PATH)
      when :doctor
        logging.merge(COMMANDS.fetch(command))
      else
        COMMANDS.fetch(command).merge(logging)
      end
    end

    def self.logging
      {
        log_level: { aliases: "-l", desc: "Set the log level (debug, info, warn, error, fatal)" },
        log_overwrite: { type: :boolean, desc: "Set to false to prevent log overwriting each time Test Kitchen runs" },
        color: { type: :boolean, lazy_default: $stdout.tty?, desc: "Toggle color output for STDOUT logger" },
      }
    end

    def self.concurrency_options(command)
      {
        concurrency: {
          aliases: "-c",
          type: :numeric,
          lazy_default: MAX_CONCURRENCY,
          desc: "Run a #{command} against all matching instances concurrently. Only N instances will run at the same time if a number is given. ",
        },
        parallel: {
          aliases: "-p",
          type: :boolean,
          desc: "[Future DEPRECATION, use --concurrency] Run a #{command} against all matching instances concurrently. ",
        },
      }
    end
    private_class_method :concurrency_options
  end
end
