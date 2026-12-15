# frozen_string_literal: true

require "json" unless defined?(JSON)
require "time" unless defined?(Time.zone_offset)
require_relative "../failure_guidance"

module Kitchen
  class TUI
    # Reads the NDJSON that Kitchen already writes, keeping invocation and VM IDs separate.
    class History
      Event = Data.define(:time, :phase, :level, :message, :action_id, :test_outcome)

      class Run
        attr_reader :id, :events, :phases, :failure, :timings, :invocation_id

        def initialize(id, instance)
          @id = id
          @instance = instance
          @events = []
          @guidance = {}
          @phases = {}
          @timings = {}
          @started = {}
          @initial_cleanup = false
          @finished = false
        end

        def append(event)
          @initial_cleanup = true if event.message == "Cleaning up any prior instances of <#{@instance}>"
          @initial_cleanup = false if event.message == "Testing <#{@instance}>"
          record_phase(event) unless event.phase.empty?
          @test_outcome = event.test_outcome if %w{running passed failed}.include?(event.test_outcome)
          @failure ||= @events.size if event.test_outcome == "failed"
          @finished ||= event.message.start_with?("Finished testing <#{@instance}> ")
          @events << event
        end

        def record_invocation(event)
          raw_id = event["kitchen_run_id"]
          @invocation_id = raw_id if raw_id.is_a?(String) && raw_id == id &&
            event["instance"] == @instance && FailureGuidance::UUID.match?(raw_id)
        end

        def record_guidance(event)
          action_id = event["action_id"]
          code = FailureGuidance.from_event(event, instance: @instance, run_id: id, action_id:)
          return unless code

          key = [event["action"], action_id]
          @guidance[key] ||= code
        end

        def guidance
          event = failed_event
          @guidance[[event.phase, event.action_id]] if event
        end

        def status
          return "Failed" if failure
          return "Passed" if @test_outcome == "passed" || (@test_outcome.nil? && @finished)

          "Recorded"
        end

        def failed_event
          return unless failure

          events[failure]
        end

        def label
          stamp = events.first&.time.to_s.sub("T", " ").slice(0, 19)
          "#{stamp}  #{id[0, 8]}  #{status}".strip
        end

        def checks
          events.flat_map do |event|
            event.message.lines.filter_map do |line|
              match = line.chomp.match(/\A\s*([×✖✓✔]|FAIL\b|PASS\b)\s+(.+)\z/)
              [match[2].strip, %w{✓ ✔ PASS}.include?(match[1]) ? "passed" : "failed"] if match
            end
          end.to_h
        end

        def converge_changes
          events.filter_map do |event|
            next unless event.phase == "converge"

            match = event.message.match(%r{\b(\d+)\s*/\s*(\d+) resources updated\b}i)
            [event.action_id, match[1].to_i, match[2].to_i] if match
          end.reverse.uniq { |action_id, *| action_id }.reverse
        end

        private

        def record_phase(event)
          name = event.phase == "destroy" && @initial_cleanup ? "cleanup" : event.phase
          timestamp = Time.iso8601(event.time) rescue nil
          @started[name] ||= timestamp
          phases[name] ||= "Observed"
          if %w{error fatal}.include?(event.level) && event.message.casecmp?("#{event.phase} failed on instance <#{@instance}>.")
            phases[name] = "Failed"
            boundary = events.rindex { |prior| prior.action_id != event.action_id || prior.phase != event.phase }
            from = boundary ? boundary + 1 : 0
            @failure ||= (from...events.size).find { |i| %w{error fatal}.include?(events[i].level) } || events.size
          elsif event.message.match?(/\AFinished (?:creating|converging|setting up|verifying|destroying) <#{Regexp.escape(@instance)}> /)
            phases[name] = "Passed" unless phases[name] == "Failed"
          else
            return
          end
          timings[name] = timestamp - @started[name] if timestamp && @started[name]
        end
      end

      attr_reader :invalid

      def initialize(path, instance = nil)
        @path = path
        @instance = instance
        reset
      end

      def runs
        runs_for(@instance)
      end

      def runs_for(instance)
        @runs.fetch(instance, {})
      end

      def refresh
        File.open(@path, "rb") do |file|
          stat = file.stat
          next if @stat && [@stat.ino, @stat.dev, @stat.size, @stat.mtime] == [stat.ino, stat.dev, stat.size, stat.mtime]

          # Kitchen may truncate or replace the file when another invocation overwrites logs.
          if @stat && (stat.ino != @stat.ino || stat.dev != @stat.dev || stat.size < @offset || !prefix_unchanged?(file))
            reset
          end
          file.seek(@offset)
          file.each_line do |line|
            break unless line.end_with?("\n")

            @offset += line.bytesize
            append(line)
          end
          @stat = stat
          @boundary = boundary_at(file)
        end
      rescue Errno::ENOENT
        reset if @stat
      end

      private

      def reset
        @runs = {}
        @offset = 0
        @stat = nil
        @boundary = nil
        @invalid = 0
      end

      def prefix_unchanged?(file)
        @boundary == boundary_at(file)
      end

      def boundary_at(file)
        length = [@offset, 512].min
        file.seek(@offset - length)
        file.read(length)
      end

      def append(line)
        data = JSON.parse(line)
        unless data.is_a?(Hash)
          @invalid += 1
          return
        end

        recorded_instance = data["instance"]
        return if @instance && recorded_instance && recorded_instance != @instance

        instance = @instance || recorded_instance
        return unless instance

        id = data["kitchen_run_id"] || data["instance_session_id"] || "unassigned"
        id = TUI.clean(id)
        runs = (@runs[instance] ||= {})
        run = (runs[id] ||= Run.new(id, instance))
        run.record_guidance(data) if data.key?("failure_guidance")
        run.record_invocation(data)
        event = Event.new(
          TUI.inline(data["timestamp"]), TUI.inline(data["action"]), TUI.inline(data["level"]),
          TUI.clean(data["message"]), TUI.inline(data["action_id"]), data["test_outcome"]
        )
        run.append(event)
      rescue JSON::ParserError
        @invalid += 1
      end
    end
  end
end
