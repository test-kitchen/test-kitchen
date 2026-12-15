# frozen_string_literal: true

require "base64" unless defined?(Base64)
require "date" unless defined?(Date)
require "json" unless defined?(JSON)
require "time" unless defined?(Time.iso8601)
require "ratatui_ruby"
require_relative "../kitchen"
require_relative "release_report"
require_relative "tui/history"
require_relative "tui/project"
require_relative "tui/view"

module Kitchen
  # Interactive instance matrix, saved log viewer and lifecycle controls.
  class TUI
    CLEANUP = %w{passing never always}.freeze
    SPINNER = %w{| / - \\}.freeze

    attr_reader :project, :screen, :cursor, :marked, :filter, :run_id, :offset,
      :horizontal, :wrap, :expanded, :follow, :notice, :prompt, :query,
      :plan, :output, :recipe, :highlight, :page, :configuration, :brief, :release_report, :share_preview

    def self.clean(text)
      text.to_s.encode("UTF-8", invalid: :replace, undef: :replace)
        .gsub(%r{\e\[[0-?]*[ -/]*[@-~]|\e\][^\a\e]*(?:\a|\e\\)}, "")
        .tr("\t", " ").gsub(/[\p{Cc}&&[^\n]]/, "")
    end

    def self.inline(text)
      clean(text).tr("\n", " ")
    end

    def initialize(loader, project: Project.new(loader))
      @project = project
      @screen = project.configured? || project.error ? :matrix : :setup
      @marked = []
      @filter = @query = ""
      @cursor = @offset = @horizontal = @recipe = 0
      @page = 1
      @probes = {}
      @expanded = @wrap = false
      @notice = @prompt = @plan = nil
    end

    def call
      view = View.new(self)
      loop do
        RatatuiRuby.run do |terminal|
          until @exit || @login
            refresh
            terminal.draw { |frame| view.draw(terminal, frame) }
            event = terminal.poll_event(timeout: 0.1)
            handle(event.modifiers.include?("ctrl") ? "ctrl+#{event.code}" : event.code) if event.is_a?(RatatuiRuby::Event::Key)
          end
        end
        break if @exit

        @notice = project.login(@login) ? "Login ended" : "Login failed"
        @login = nil
      end
    ensure
      project.close
    end

    def refresh
      now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      return if @next_refresh && now < @next_refresh

      @next_refresh = now + 0.35
      project.refresh_histories
      checking = project.job
      if (result = project.reap)
        action, status, text = result
        @notice = "#{action.capitalize} #{status.success? ? "finished" : "failed (#{status.exitstatus || status.termsig})"}"
        if ["doctor", "list", "publish status"].include?(action)
          @screen = action == "publish status" ? :release_status : :output
          @offset = 0
          if action == "list"
            @output = probe_output(text)
            @probes[checking.targets.first] = @output.lines.first(2).map(&:strip).join(" · ") if status.success?
          elsif action == "publish status"
            @output = release_report_output(text, status)
          else
            @output = text
          end
        elsif !status.success? && !text.empty?
          @last_output = text
        end
      end
      if %i{brief log}.include?(screen)
        if follow
          @run_id = runs.last&.id
        elsif !run
          selected = runs.reverse.find(&:failure) || runs.last
          @screen = :log unless selected&.failure
          select_run(selected)
        end
      end
    rescue SystemCallError => e
      @notice = e.message
    end

    def release_filters_available?
      @release_report&.fetch(:findings)&.any?
    end

    def visible_instances
      terms = filter.downcase.split
      project.instances.select do |instance|
        terms.all? do |term|
          key, value = term.split(":", 2)
          case key
          when "suite" then value && instance.suite.name.downcase.include?(value)
          when "platform" then value && instance.platform.name.downcase.include?(value)
          when "status" then value && project.status(instance).downcase.include?(value)
          else instance.name.downcase.include?(term) || project.status(instance).downcase.include?(term)
          end
        end
      end
    end

    def current
      visible_instances[cursor]
    end

    def focused_instance
      @focus_instance || current
    end

    def runs
      instance = focused_instance
      instance ? project.runs(instance) : []
    end

    def run
      runs.find { |candidate| candidate.id == run_id }
    end

    def diagnostic_command
      name = focused_instance&.name
      return unless project.instances.one? { |instance| instance.name == name }

      FailureGuidance.command(name)
    end

    def guidance_summary
      FailureGuidance::SUMMARIES[run&.guidance]
    end

    def spinner
      SPINNER[(Process.clock_gettime(Process::CLOCK_MONOTONIC) * 9).to_i % SPINNER.size]
    end

    def resize(page)
      @page = [page, 1].max
    end

    def log_position(rows)
      if @jump
        row = rows.index { |index, _| index == @jump } || 0
        @offset = [row - page / 3, 0].max
        @jump = nil
      end
      limit = [rows.size - page, 0].max
      @offset = follow ? limit : offset.clamp(0, limit)
    end

    def last_probe(instance)
      @probes[instance.name]
    end

    def pending_events
      return 0 unless @paused_run && @paused_run == run_id && run

      [run.events.size - @paused_size, 0].max
    end

    def limit_detail_scroll(count)
      @offset = offset.clamp(0, [count - [page - 2, 1].max, 0].max)
    end

    def compare
      source = run
      return ["No run selected."] unless source

      index = runs.index(source)
      return ["No earlier run to compare."] if index == 0

      earlier = runs[index - 1]
      result = ["#{earlier.label}  ->  #{source.label}", "", "Phase timings (earlier -> selected)"]
      (earlier.timings.keys | source.timings.keys).each do |phase|
        left, right = [earlier, source].map { |candidate| candidate.timings[phase] }
        delta = left && right ? format(" (%+.2fs)", right - left) : ""
        result << "#{phase}: #{duration(left)} -> #{duration(right)}#{delta}"
      end
      result.push("", "Changed verifier checks")
      changed = (earlier.checks.keys | source.checks.keys).filter_map do |check|
        left, right = [earlier.checks[check], source.checks[check]]
        "#{check}: #{left || "unreported"} -> #{right || "unreported"}" if left != right
      end
      result.concat(changed.empty? ? ["No comparable changes were reported."] : changed)
      result.push("", "First error")
      [earlier, source].each do |candidate|
        result << "#{candidate.id[0, 8]}: #{candidate.failed_event&.message&.lines&.first&.strip || "None recorded"}"
      end
      result.push("", "Converge changes")
      [earlier, source].each do |candidate|
        changes = candidate.converge_changes
        counts = changes.map { |_, updated, total| "#{updated}/#{total} resources updated" }
        if changes.size > 1 && changes.last[0] != ""
          counts << "repeat converge: #{changes.last[1] == 0 ? "no resource changes" : "resources changed"}"
        end
        result << "#{candidate.id[0, 8]}: #{counts.empty? ? "Unreported" : counts.join(", ")}"
      end
      result
    end

    def handle(key)
      if key == "ctrl+c" && prompt
        @prompt = nil
        return
      end
      if prompt
        edit_prompt(key)
        return
      end
      if %w{q ctrl+c}.include?(key)
        if project.job
          @notice = "Wait for the current Kitchen action to finish before quitting"
        else
          @exit = true
        end
        return
      end
      case screen
      when :matrix then matrix_key(key)
      when :log then log_key(key)
      when :brief then brief_key(key)
      when :share_preview then share_preview_key(key)
      when :plan then plan_key(key)
      when :setup then setup_key(key)
      when :actions then actions_key(key)
      when :release_status then release_status_key(key)
      else detail_key(key)
      end
    rescue SystemCallError => e
      @notice = e.message
    end

    private

    def duration(seconds)
      seconds ? format("%.2fs", seconds) : "unreported"
    end

    def matrix_key(key)
      case key
      when "up", "k" then @cursor = [cursor - 1, 0].max
      when "down", "j" then @cursor = [cursor + 1, [visible_instances.size - 1, 0].max].min
      when "/" then @prompt = { kind: :filter, text: filter.dup }
      when " " then toggle_mark
      when "l" then open_log(current, brief: true)
      when "enter" then open_plan("test")
      when "a" then open_actions(current)
      when "i" then open_config(current)
      when "g"
        project.refresh
        @cursor = 0
        @marked &= project.instances.map(&:name)
      when "x"
        if @last_output
          open_detail(:output)
          @output = @last_output
        end
      end
    end

    def toggle_mark
      return unless current

      name = current.name
      @marked = marked.include?(name) ? marked - [name] : marked + [name]
    end

    def open_log(instance, brief: false)
      return unless instance

      @focus_instance = instance
      @notice = nil
      selected = runs.reverse.find(&:failure) || runs.last
      @screen = brief && selected&.failure ? :brief : :log
      select_run(selected)
    end

    def select_run(run)
      @run_id = run&.id
      @offset = @horizontal = 0
      @follow = false
      @paused_run = nil
      @highlight = @jump = run&.failure
      @brief = nil
      @brief = project.brief(focused_instance, run.id) if screen == :brief && run
    end

    def step_failure(direction)
      position = runs.index(run)
      pool = direction < 0 ? runs.take(position || runs.size).reverse : runs.drop((position || -1) + 1)
      candidate = pool.find(&:failure)
      if candidate
        select_run(candidate)
      else
        @notice = "No #{direction < 0 ? "earlier" : "newer"} failure"
      end
    end

    def move_offset(amount)
      @jump = nil
      @offset = [offset + amount, 0].max
      pause_follow
    end

    def jump(event_index)
      pause_follow
      @highlight = @jump = event_index
    end

    def pause_follow
      if follow && run
        @paused_run = run_id
        @paused_size = run.events.size
      end
      @follow = false
    end

    def switch_log_instance(direction)
      instances = visible_instances
      return if instances.empty?

      @cursor = ((instances.index(focused_instance) || 0) + direction) % instances.size
      open_log(instances[cursor], brief: screen == :brief)
    end

    def brief_key(key)
      case key
      when "d" then copy_text(diagnostic_command, "diagnostic command")
      when "r" then copy_text(run&.invocation_id, "run ID")
      when "s" then preview_share
      when "enter", "l"
        @screen = :log
        @offset = 0
        jump(run.failure) if run&.failure
      when "[" then step_failure(-1)
      when "]" then step_failure(1)
      when "tab", "back_tab" then switch_log_instance(key == "tab" ? 1 : -1)
      when "a" then open_actions(focused_instance)
      when "i" then open_config(focused_instance)
      else detail_key(key)
      end
    end

    def preview_share
      return unless run&.failure

      event = run.failed_event
      summary = guidance_summary || "Kitchen recorded a failure. Review the full log locally for details."
      fields = ["Test Kitchen failure brief"]
      fields << "Run ID: #{run.invocation_id}" if run.invocation_id
      fields << "Failed phase: #{event.phase}" if FailureGuidance::PHASES.include?(event.phase)
      fields << summary
      command = diagnostic_command
      fields << "Check the current instance: #{command}" if command
      @share_preview = fields.join("\n").freeze
      @brief_offset = @offset
      @offset = 0
      @screen = :share_preview
    end

    def share_preview_key(key)
      case key
      when "enter" then copy_text(share_preview, "failure brief")
      when "esc"
        @screen = :brief
        @offset = @brief_offset
        @share_preview = nil
      else detail_key(key)
      end
    end

    def copy_text(value, description)
      return @notice = "No #{description} available" unless value

      # OSC 52 sends text to the clipboard of the terminal displaying Kitchen.
      $stdout.write("\e]52;c;#{Base64.strict_encode64(value)}\a")
      $stdout.flush
      @notice = "Sent #{description} to the terminal clipboard"
    end

    def log_key(key)
      case key
      when "esc", "l" then back_to_matrix
      when "up", "k" then move_offset(-1)
      when "down", "j" then move_offset(1)
      when "page_up" then move_offset(-page)
      when "page_down" then move_offset(page)
      when "home" then move_offset(-offset)
      when "end" then move_offset(1 << 30)
      when "left" then @horizontal = [horizontal - 12, 0].max
      when "right" then @horizontal += 12 unless wrap
      when "/" then @prompt = { kind: :search, text: query.dup }
      when "n", "N" then find(key == "n" ? 1 : -1)
      when "e", "E" then seek_event(key == "e" ? 1 : -1) { |entry| %w{error fatal}.include?(entry.level) }
      when "p", "P" then seek_event(key == "p" ? 1 : -1, phases: true)
      when "[" then step_failure(-1)
      when "]" then step_failure(1)
      when "f" then jump(run.failure) if run&.failure
      when "t"
        select_run(runs.last)
        @follow = true
      when "w"
        @wrap = !wrap
        @horizontal = 0
      when "z" then @expanded = !expanded
      when "tab", "back_tab" then switch_log_instance(key == "tab" ? 1 : -1)
      when "b"
        if run&.failure
          @screen = :brief
          select_run(run)
        end
      when "c" then open_detail(:compare)
      when "a" then open_actions(focused_instance)
      when "i" then open_config(focused_instance)
      end
    end

    def find(direction)
      return if query.empty?

      seek_event(direction, message: "No match for #{query}") { |entry| entry.message.downcase.include?(query.downcase) }
    end

    def seek_event(direction, phases: false, message: "No matching event", &predicate)
      events = run&.events
      return if events.nil? || events.empty?

      start = highlight || (direction > 0 ? -1 : 0)
      indices = (1..events.size).lazy.map { |distance| (start + distance * direction) % events.size }
      match = indices.find do |index|
        if phases
          previous = index == 0 ? nil : events[index - 1]
          !events[index].phase.empty? && previous&.phase != events[index].phase
        else
          predicate.call(events[index])
        end
      end
      match ? jump(match) : @notice = message
    end

    def edit_prompt(key)
      case key
      when "esc" then @prompt = nil
      when "backspace" then prompt[:text].chop!
      when "enter"
        case prompt[:kind]
        when :filter
          @filter = prompt[:text]
          @cursor = 0
        when :"artifact id" then start_release_status(prompt[:text].strip)
        when :minimum_score, :first_seen_since then set_release_filter(prompt[:kind], prompt[:text].strip)
        else
          @query = prompt[:text]
          find(1)
        end
        @prompt = nil
      else
        prompt[:text] << key if key.length == 1
      end
    end

    def open_plan(action)
      return @notice = "A Kitchen action is running" if project.job

      targets = action == "test" && !marked.empty? ? marked.dup : [focused_instance&.name].compact
      return if targets.empty?

      @plan = { action:, targets:, concurrency: 1, cleanup: 0, return_to: screen, offset: }
      @screen = :plan
      @offset = 0
    end

    def plan_key(key)
      case key
      when "up", "k" then move_offset(-1)
      when "down", "j" then move_offset(1)
      when "page_up" then move_offset(-page)
      when "page_down" then move_offset(page)
      when "esc"
        @screen = plan[:return_to]
        @offset = plan[:offset]
        @plan = nil
      when "+", "=" then plan[:concurrency] = [plan[:concurrency] + 1, plan[:targets].size].min
      when "-" then plan[:concurrency] = [plan[:concurrency] - 1, 1].max
      when "d" then plan[:cleanup] = (plan[:cleanup] + 1) % CLEANUP.size
      when "y"
        if project.start(plan[:action], plan[:targets], plan_options)
          @notice = "Started #{plan[:action]} for #{plan[:targets].size} instance(s)"
          @screen = plan[:return_to] == :actions ? @back : plan[:return_to]
          @offset = plan[:return_to] == :actions ? @detail_offset : plan[:offset]
          @focus_instance = nil if screen == :matrix
          @plan = nil
        else
          @notice = "Could not start the selected Kitchen action"
        end
      end
    end

    public

    def plan_options
      options = %w{--no-log-overwrite --no-color}
      if plan[:action] == "test"
        options += ["--concurrency", plan[:concurrency].to_s, "--destroy", CLEANUP[plan[:cleanup]]]
      end
      options
    end

    private

    def open_detail(screen)
      @back = @screen
      @screen = screen
      @detail_offset = @offset
      @offset = 0
    end

    def open_actions(instance)
      return unless instance

      @focus_instance = instance
      open_detail(:actions)
    end

    def open_config(instance)
      return unless instance

      @focus_instance = instance
      @configuration = project.configuration(instance)
      open_detail(:config)
    end

    def restore_detail
      @screen = @back || :matrix
      @offset = @detail_offset || 0
      @focus_instance = nil if screen == :matrix
    end

    def actions_key(key)
      case key
      when "esc" then restore_detail
      when "v" then open_plan("verify")
      when "c" then open_plan("converge")
      when "l"
        if project.job
          @notice = "Wait for the running action before opening a login"
        else
          @login = focused_instance
        end
      when "d" then start_diagnostic("doctor")
      when "p" then start_diagnostic("list")
      when "r"
        @prompt = { kind: :"artifact id", text: +"" } if focused_instance.release_status_supported?
      end
    end

    def detail_key(key)
      case key
      when "esc" then screen == :brief ? back_to_matrix : restore_detail
      when "up", "k" then move_offset(-1)
      when "down", "j" then move_offset(1)
      when "page_up" then move_offset(-page)
      when "page_down" then move_offset(page)
      when "d" then start_diagnostic("doctor") if screen == :config
      when "v" then start_diagnostic("list") if screen == :config
      end
    end

    def start_release_status(artifact_id)
      return @notice = "Enter an artifact ID" if artifact_id.empty?

      started = project.start("publish status", [focused_instance.name], ["--artifact-id=#{artifact_id}", "--json"])
      @notice = started ? "Reading release status" : "A Kitchen action is running"
    end

    def release_report_output(text, status)
      @release_report = nil
      @release_filters = {}
      return text unless status.success?

      report = JSON.parse(text, symbolize_names: true)
      output = ReleaseReport.lines(report)
      @release_report = report
      self.class.clean(output.join("\n"))
    rescue JSON::ParserError, KeyError, TypeError, NoMethodError
      "Kitchen returned an invalid release report."
    end

    def release_status_key(key)
      return detail_key(key) unless release_filters_available?

      case key
      when "s"
        @release_filters[:high_only] = !@release_filters[:high_only]
        apply_release_filters
      when "m"
        @prompt = { kind: :minimum_score, label: "Min score (0–10)", text: @release_filters[:minimum_score].to_s.dup }
      when "d"
        @prompt = { kind: :first_seen_since, label: "Since (YYYY-MM-DD UTC)", text: @release_filters[:first_seen_since].to_s.dup }
      when "x"
        @release_filters.clear
        apply_release_filters
      else
        detail_key(key)
      end
    end

    def set_release_filter(kind, text)
      value = if !text.empty? && kind == :minimum_score
                score = Float(text, exception: false)
                return @notice = "Enter a score from 0 to 10, or leave blank." unless score&.between?(0, 10)

                score
              elsif !text.empty?
                raise Date::Error unless text.match?(/\A\d{4}-\d{2}-\d{2}\z/)

                Date.iso8601(text, Date::GREGORIAN)
              end
      @release_filters[kind] = value
      apply_release_filters
    rescue Date::Error
      @notice = "Enter a valid UTC date (YYYY-MM-DD), or leave blank."
    end

    def apply_release_filters
      all = @release_report.fetch(:findings)
      high_only, minimum_score, since = @release_filters.values_at(:high_only, :minimum_score, :first_seen_since)
      findings = all.select do |finding|
        score = finding[:score]
        (!high_only || %w{high critical}.include?(finding[:severity])) &&
          (!minimum_score || (score.is_a?(Numeric) && score >= minimum_score)) &&
          (!since || first_seen_since?(finding, since))
      end

      active = [
        ("High/Critical" if high_only),
        ("score ≥ #{minimum_score}" if minimum_score),
        ("first seen since #{since} UTC" if since),
      ].compact
      lines = if active.empty?
                ReleaseReport.lines(@release_report)
              else
                ["Showing #{findings.size} of #{all.size} findings · #{active.join(" · ")}",
                 *ReleaseReport.lines(@release_report.merge(findings:), empty_message: "No findings match the filters.")]
              end
      @output = self.class.clean(lines.join("\n"))
      @notice = nil
      @offset = 0
    end

    def first_seen_since?(finding, since)
      timestamp = finding[:first_observed_at]
      timestamp.is_a?(String) && Time.iso8601(timestamp).utc.to_date >= since
    rescue ArgumentError
      false
    end

    def start_diagnostic(action)
      options = action == "list" ? %w{--probe --json --no-log-overwrite} : %w{--no-log-overwrite --no-color}
      @notice = project.start(action, [focused_instance.name], options) ? "Checking #{focused_instance.name}" : "A Kitchen action is running"
    end

    def probe_output(text)
      data = JSON.parse(text).first&.fetch("status", {}) || {}
      probe = data["transport_probe"] || {}
      ["Driver: #{data["state"] || "unknown"}", "Transport: #{probe["state"] || "unknown"}", probe["message"]].compact.join("\n")
    rescue JSON::ParserError
      text
    end

    def back_to_matrix
      @screen = :matrix
      @focus_instance = nil
    end

    def setup_key(key)
      case key
      when "up", "down", "tab" then @recipe = (recipe + 1) % Project::RECIPES.size
      when "enter"
        @notice = project.write_config(recipe)
        @screen = :matrix if project.configured?
      end
    end
  end
end
