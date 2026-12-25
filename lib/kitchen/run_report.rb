# frozen_string_literal: true

require_relative "run_record"

module Kitchen
  # Reads the archived or ordinary structured logs for a specific invocation.
  class RunReport
    FAILURE_LEVELS = %w{error fatal}.freeze
    FINISHED = {
      "create" => "creating", "converge" => "converging", "setup" => "setting up",
      "verify" => "verifying", "destroy" => "destroying"
    }.freeze
    END_BANNER = "Test Kitchen is finished."

    attr_reader :metadata

    def initialize(log_root, selector)
      @log_root = log_root
      @selector = selector
      @pattern = Regexp.new(selector) unless all_instances?
    rescue RegexpError => e
      raise Kitchen::UserError, "Invalid instance selector: #{e.message}"
    end

    def latest_run_id
      start_times = {}
      visit_sources(sources) do |event, _path|
        next unless candidate?(event)
        next unless (id = event["kitchen_run_id"]).is_a?(String)

        time = event["timestamp"].to_s
        previous = start_times[id]
        start_times[id] = time if previous.nil? || previous.empty? || (!time.empty? && time < previous)
      end
      start_times.max_by { |id, time| [time, id] }&.first
    end

    def each_event(run_id, include_completion: false)
      archives = RunRecord.archive_paths(@log_root, run_id)
      @metadata = archives.first && RunRecord.metadata(File.join(File.dirname(archives.first), RunRecord::MANIFEST))
      paths = archives.empty? ? current_paths : archives
      exact = !all_instances? && exact_instance?(paths, run_id)
      visit_sources(paths) do |event, path|
        next unless event["kitchen_run_id"] == run_id
        next unless candidate?(event, exact:) || (include_completion && completion?(event))

        yield event, path
      end
    end

    def brief(run_id, &visible)
      summary = Summary.new(run_id)
      each_event(run_id, include_completion: true) { |event, path| summary.add(event, path, visible.call(event)) }
      return if summary.empty? && (!metadata || !all_instances?)

      return if !all_instances? && !summary.has_instances?

      summary.render(all_instances? ? metadata : metadata&.slice("started_at", "command", "selector"))
    end

    def self.line(message)
      message.to_s
        .gsub(%r{\e\[[0-?]*[ -/]*[@-~]}, "")
        .gsub(/[[:cntrl:]]+/, " ").strip[0, 240]
    end

    private

    def all_instances?
      @selector.nil? || @selector == "all"
    end

    def candidate?(event, exact: false)
      return true if all_instances?
      return event["instance"] == @selector if exact

      @pattern.match?(event["instance"].to_s) && event["instance"].is_a?(String)
    end

    def completion?(event)
      !event["instance"] && event["event_type"] == "banner" && event["message"].to_s.start_with?(END_BANNER)
    end

    def exact_instance?(paths, run_id)
      found = false
      visit_sources(paths) do |event, _path|
        if event["kitchen_run_id"] == run_id && event["instance"] == @selector
          found = true
          break
        end
      end
      found
    end

    def current_paths
      Dir.glob(File.join(@log_root, "*.ndjson")).sort
    end

    def sources
      current_paths + RunRecord.archive_paths(@log_root)
    end

    def visit_sources(paths)
      paths.each do |path|
        File.foreach(path, encoding: Encoding::UTF_8) do |line|
          event = JSON.parse(line)
          next unless event.is_a?(Hash)
          next if File.basename(path) == "kitchen.ndjson" && event["instance"]

          yield event, path
        rescue JSON::ParserError
          # A writer may still be finishing this record.
          next
        end
      rescue Errno::ENOENT
        # A completed run can be pruned by a concurrent invocation.
        next
      end
    end

    class Summary
      def initialize(run_id)
        @run_id = run_id
        @instances = {}
        @paths = {}
        @count = 0
        @global_error = nil
        @finished = false
      end

      def add(event, path, visible)
        @count += 1
        @paths[path] = true
        message = event["message"].to_s
        if (instance = event["instance"])
          (@instances[instance] ||= InstanceSummary.new(instance)).add(event, message, visible)
        else
          @finished ||= event["event_type"] == "banner" && message.start_with?(END_BANNER)
          @global_error ||= RunReport.line(message) if visible && FAILURE_LEVELS.include?(event["level"])
        end
      end

      def empty?
        @count == 0
      end

      def has_instances?
        !@instances.empty?
      end

      def render(metadata)
        lines = ["Kitchen run #{RunReport.line(@run_id)}"]
        if metadata
          lines << "#{RunReport.line(metadata["started_at"])}  kitchen #{RunReport.line(metadata["command"])} #{RunReport.line(metadata["selector"])}"
        end
        lines << "Result: #{result(metadata)}"
        @instances.sort.each do |_, instance|
          lines.concat(instance.render(@finished))
        end
        if @instances.values.none?(&:failed?)
          message = metadata&.fetch("error", nil) || @global_error
          lines << "Error: #{RunReport.line(message)}" if message && !message.empty?
        end
        lines.concat(@paths.keys.map { |path| "Full log: #{RunReport.line(path)}" })
        lines.join("\n")
      end

      private

      def result(metadata)
        return "FAIL" if metadata&.fetch("result", nil) == "failed" || @instances.values.any?(&:failed?)
        return "PASS" if @finished || metadata&.fetch("result", nil) == "passed"
        return "PASS" if has_instances? && @instances.values.all?(&:passed?)

        "UNKNOWN"
      end
    end

    class InstanceSummary
      def initialize(name)
        @name = name
        @phases = {}
        @evidence = {}
        @warnings = 0
        @failure = nil
        @cleanup = false
        @finished = false
      end

      def add(event, message, visible)
        @cleanup = true if message == "Cleaning up any prior instances of <#{@name}>"
        @cleanup = false if message == "Testing <#{@name}>"
        @finished ||= message.start_with?("Finished testing <#{@name}> ")
        @warnings += 1 if visible && event["level"] == "warn"
        record_test_outcome(event["test_outcome"], message, visible)
        action = event["action"]
        return unless FINISHED.key?(action)

        phase = action == "destroy" && @cleanup ? "cleanup" : action
        @phases[phase] ||= "observed"
        if FAILURE_LEVELS.include?(event["level"])
          record_error(phase, action, message, event["action_id"], visible)
        elsif message.start_with?("Finished #{FINISHED.fetch(action)} <#{@name}> ") && @phases[phase] != "failed"
          @phases[phase] = "passed"
        end
      end

      def failed?
        !@failure.nil?
      end

      def passed?
        !failed? && (@test_outcome == "passed" || (@test_outcome.nil? && @finished))
      end

      def render(finished)
        status = if failed?
                   "FAIL (#{@failure.first})"
                 elsif passed? || (finished && @test_outcome.nil?)
                   "PASS"
                 else
                   "UNKNOWN"
                 end
        lines = ["#{RunReport.line(@name)}: #{status}"]
        lines << "  Phases: #{@phases.map { |phase, state| "#{phase} #{state}" }.join(", ")}" unless @phases.empty?
        error = failed? && @evidence[@failure]
        lines << "  Error: #{error}" if error
        lines << "  Warnings: #{@warnings}" if @warnings > 0
        lines
      end

      private

      def record_test_outcome(outcome, message, visible)
        return unless %w{running passed failed}.include?(outcome)

        @test_outcome = outcome
        return unless outcome == "failed"

        key = ["test", nil]
        @failure ||= key
        @evidence[key] ||= RunReport.line(message) if visible
      end

      def record_error(phase, action, message, action_id, visible)
        key = [phase, action_id]
        marker = "#{action} failed on instance <#{@name}>."
        if message.casecmp?(marker)
          @phases[phase] = "failed"
          @failure ||= key
        elsif visible
          evidence = message.delete_prefix("Message: ")
          return if evidence.empty? || evidence.start_with?("---", "/", "Class:", "Action #")
          return if evidence.match?(/:[0-9]+:in /)

          @evidence[key] ||= RunReport.line(evidence)
        end
      end
    end
  end
end
