# frozen_string_literal: true

require "rbconfig" unless defined?(RbConfig)
require "shellwords" unless defined?(Shellwords)
require "tempfile" unless defined?(Tempfile)
require "yaml"
require_relative "../run_report"

module Kitchen
  class TUI
    # Keeps lifecycle execution in the normal Kitchen command and plugin paths.
    class Project
      RECIPES = ["Local shell smoke test", "Dummy walkthrough"].freeze
      PLUGINS = %i{driver transport provisioner verifier}.freeze
      DISPLAY_SETTINGS = %i{shell_type port ssh_port sudo remote_exec max_ssh_sessions winrm_transport}.freeze

      attr_reader :root, :instances, :error, :job

      def initialize(loader, root: Dir.pwd, executable: File.expand_path("../../../bin/kitchen", __dir__))
        @loader = loader
        @root = root
        @executable = executable
        refresh
      end

      def refresh
        close
        @error = nil
        @paths = @loader.configuration_paths
        @histories ||= {}
        @retained ||= {}
        @instances = []
        return unless configured?

        config = Kitchen::Config.new(loader: @loader, kitchen_root: root, log_overwrite: false, colorize: false)
        @instances = config.instances.to_a.sort_by(&:name)
      rescue Kitchen::UserError, Kitchen::ClientError => e
        @error = e.message
      end

      def close
        Array(@instances).each do |instance|
          instance.logger.logdev&.close
          instance.logger.structured_logdev&.close
        end
        @instances = []
      end

      def configured?
        @paths && File.file?(@paths[:project])
      end

      def history(instance)
        path = instance.structured_log_path
        @histories[path] ||= History.new(path, instance.name)
      end

      def refresh_histories
        instances.each { |instance| history(instance).refresh }
        paths = RunRecord.archive_paths(log_root)
        @retained = paths.to_h do |path|
          archive = @retained[path] || History.new(path)
          archive.refresh
          [path, archive]
        end
      end

      def runs(instance)
        current = history(instance).runs
        return current.values if @retained.empty?

        retained = @retained.each_value.reduce({}) { |all, archive| all.merge!(archive.runs_for(instance.name)) }
        return current.values if retained.empty?

        current.merge(retained).values.each_with_index.sort_by do |run, index|
          [run.events.first.time, index]
        end.map(&:first)
      end

      def brief(instance, run_id)
        RunReport.new(log_root, self.class.selector([instance.name])).brief(run_id) { true }
      end

      def status(instance)
        if job&.targets&.include?(instance.name)
          return "Running" unless %w{doctor list}.include?(job.action)
        end

        last_run = runs(instance).last
        last_run&.status || (instance.last_error ? "Failed" : instance.last_action || "Ready")
      rescue SystemCallError => e
        @error = e.message
        "Unavailable"
      end

      def configuration(instance)
        paths = @paths.map do |layer, path|
          "#{layer.to_s.capitalize}: #{path}#{File.file?(path) ? "" : " (missing)"}"
        end
        plugins = PLUGINS.map do |role|
          plugin = instance.public_send(role)
          info = plugin.diagnose_plugin
          settings = plugin.diagnose.slice(*DISPLAY_SETTINGS).filter_map do |key, value|
            "#{key}=#{value}" if value.is_a?(String) || value.is_a?(Numeric) || value == true || value == false
          end
          ["#{role.to_s.capitalize}: #{plugin.name} #{info[:version]}".rstrip, *settings.map { |setting| "  #{setting}" }]
        end
        [
          "Effective configuration for #{instance.name}",
          "Suite: #{instance.suite.name}   Platform: #{instance.platform.name}",
          *plugins.flatten,
          "",
          "Configuration sources (lowest to highest priority)",
          *paths,
          "",
          "Full effective settings: #{command_preview("diagnose", [instance.name], %w{--loader --plugins})}",
          "[d] Doctor checks   [v] Probe driver and transport status",
        ]
      end

      def preview(recipe)
        driver = recipe == 0 ? "exec" : "dummy"
        data = {
          "driver" => { "name" => driver },
          "transport" => { "name" => driver },
          "provisioner" => { "name" => recipe == 0 ? "shell" : "dummy" },
          "verifier" => { "name" => recipe == 0 ? "shell" : "dummy" },
          "platforms" => [{ "name" => "local" }],
          "suites" => [{ "name" => "default" }],
        }
        if recipe == 0
          data["provisioner"]["command"] = "echo Preparing Test Kitchen"
          data["verifier"]["command"] = "echo Test Kitchen smoke test passed"
        end
        YAML.dump(data)
      end

      def write_config(recipe)
        return "A project configuration already exists" if configured?
        return "Resolve the configured file path first" unless @paths

        path = @paths.fetch(:project)
        File.open(path, File::WRONLY | File::CREAT | File::EXCL) { |file| file.write(preview(recipe)) }
        refresh
        "Wrote #{path}"
      rescue SystemCallError => e
        e.message
      end

      def command_preview(action, targets, options = [])
        tokens = ["kitchen", *arguments(action, targets, options)]
        return Shellwords.join(tokens) unless Gem.win_platform?

        tokens.map { |token| token.match?(/\A[\w-]+\z/) ? token : "'#{token.gsub("'", "''")}'" }.join(" ")
      end

      def start(action, targets, options = [])
        return if job

        known_names = instances.map(&:name)
        return if targets.empty? || (targets - known_names).any?

        @job = Job.new(action, targets, argv(action, targets, options), root)
        true
      end

      def reap
        return unless job

        result = job.poll
        @job = nil if result
        result
      end

      def login(instance)
        system(*argv("login", [instance.name], %w{--no-log-overwrite}), chdir: root)
      end

      def self.selector(targets)
        # Thor receives an argument beginning with an anchor, never an option.
        "\\A(?:#{targets.map { |name| Regexp.escape(name) }.join("|")})\\z"
      end

      private

      def log_root
        File.join(root, Kitchen::DEFAULT_LOG_DIR)
      end

      def argv(action, targets, options)
        [RbConfig.ruby, @executable, *arguments(action, targets, options)]
      end

      def arguments(action, targets, options)
        return [action, *options, "--exact", "--", *targets] if action == "test" || (action == "doctor" && targets.one?)

        [*action.split, self.class.selector(targets), *options]
      end

      class Job
        attr_reader :action, :targets

        def initialize(action, targets, argv, root)
          @action = action
          @targets = targets
          @output = Tempfile.new("kitchen-tui")
          @errors = Tempfile.new("kitchen-tui-errors") if action == "publish status"
          @pid = Process.spawn(*argv, chdir: root, in: File::NULL, out: @output, err: @errors || %i{child out})
        rescue SystemCallError
          @output&.close!
          @errors&.close!
          raise
        end

        def poll
          result = Process.waitpid2(@pid, Process::WNOHANG)
          return unless result

          status = result.last
          if @errors && status.success?
            @output.rewind
            return [action, status, @output.read]
          end

          text = output_tail(@output)
          text += output_tail(@errors) if @errors
          [action, status, TUI.clean(text)]
        ensure
          if result
            @output.close!
            @errors&.close!
          end
        end

        private

        def output_tail(file)
          file.seek([file.size - 131_072, 0].max)
          file.read
        end
      end
    end
  end
end
