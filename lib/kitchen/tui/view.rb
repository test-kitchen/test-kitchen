# frozen_string_literal: true

module Kitchen
  class TUI
    # Responsive terminal layout. Only the visible rows are sent to the renderer.
    class View
      PHASES = %w{create converge setup verify destroy}.freeze
      WIDE = 185

      def initialize(app)
        @app = app
        @rows = []
      end

      def draw(tui, frame)
        @tui = tui
        @frame = frame
        area = frame.area
        if area.width < 36 || area.height < 10
          panel(area, "Enlarge the terminal  [q] Quit")
          return
        end

        top, body, footer = split(area, :vertical, [tui.fixed(2), tui.constraint_min(1), tui.fixed(3)])
        draw_header(top)
        @app.resize(body.height)
        case @app.screen
        when :matrix then draw_matrix(body)
        when :log then draw_log(body)
        when :setup then draw_setup(body)
        else draw_detail(body)
        end
        draw_footer(footer)
      end

      private

      def split(area, direction, constraints)
        @tui.layout_split(area, direction:, constraints:)
      end

      def panel(area, text)
        @frame.render_widget(@tui.paragraph(text:), area)
      end

      def line(text, color = nil, selected: false)
        style = {}
        style[:fg] = color if color && ENV["NO_COLOR"].to_s.empty?
        style[:modifiers] = [:reversed] if selected
        @tui.line(spans: [@tui.span(content: TUI.inline(text), style:)])
      end

      def draw_header(area)
        title = " Test Kitchen / #{File.basename(@app.project.root)}"
        if (job = @app.project.job)
          left, right = split(area, :horizontal, [@tui.percent(47), @tui.percent(53)])
          panel(left, [line(title, :yellow), line("─" * left.width, :dark_gray)])
          status = "#{@app.spinner} Running #{job.action} · #{job.targets.join(", ")}"
          panel(right, [line(status, :cyan), line("─" * right.width, :dark_gray)])
        else
          panel(area, [line(title, :yellow), line("─" * area.width, :dark_gray)])
        end
      end

      def draw_matrix(area)
        project = @app.project
        if project.error
          panel(area, [line(project.error, :red), line("Fix the configuration and press [g] to reload.")])
          return
        end

        instances = @app.visible_instances
        status = " #{@app.marked.size} marked  ·  Filter: #{@app.filter.empty? ? "all instances" : @app.filter}"
        columns = area.width >= 100
        name_width = columns ? [area.width - 67, 48].min : area.width - 17
        header = "   #{fit("Instance", name_width)}"
        header += "  #{PHASES.map { |phase| phase.capitalize.ljust(10) }.join}" if columns
        lines = [line(status, :yellow), line("#{header}  Status", :gray)]
        if instances.empty?
          lines << line(" No matching instances. Use [/] to change the filter.")
        end
        row_count = area.height - 2
        start = [@app.cursor - row_count + 1, 0].max
        instances.drop(start).first(row_count).each_with_index do |instance, index|
          selected = start + index == @app.cursor
          marked = @app.marked.include?(instance.name)
          row = " #{marked ? "*" : " "} #{fit(instance.name, name_width)}"
          if columns
            phases = project.runs(instance).last&.phases || {}
            row += "  #{PHASES.map { |phase| (phases[phase] || "—").ljust(10) }.join}"
          end
          state = project.status(instance)
          state = "#{@app.spinner} #{state}" if state == "Running"
          lines << line("#{row}  #{state}", state.include?("Running") ? :cyan : status_color(state), selected:)
        end
        panel(area, lines)
      end

      def draw_log(area)
        instance = @app.focused_instance
        unless instance && @app.run
          panel(area, [line(" #{instance&.name}", :yellow), line(" No recorded runs. Kitchen reads history from .kitchen/logs/*.ndjson.")])
          return
        end

        source = @app.run
        if area.width >= WIDE && !@app.expanded
          side, area = split(area, :horizontal, [@tui.fixed(44), @tui.constraint_min(1)])
          draw_sidebar(side)
        end
        heading, content = split(area, :vertical, [@tui.fixed(3), @tui.constraint_min(1)])
        @app.resize(content.height)
        prepare_rows(source, content.width)
        top = @app.log_position(@rows)
        visible = @rows.slice(top, content.height) || []
        latest = @app.runs.last
        pending = @app.pending_events
        tail = if @app.follow
                 "Following"
               else
                 latest == source ? "Paused" : "Saved run"
               end
        tail += " · #{pending} new events" if pending > 0
        panel(heading, [
          line(" #{instance.name}  ·  #{source.label}  ·  #{tail}", :yellow),
          line(" Rows #{visible.empty? ? 0 : top + 1}–#{top + visible.size} / #{@rows.size}   [w] Wrap #{@app.wrap ? "on" : "off"}   [t] Follow latest", :gray),
          line("─" * heading.width, :dark_gray),
        ])
        panel(content, visible.map do |index, text|
          event = source.events[index]
          color = case event.level
                  when "error", "fatal" then :light_red
                  when "warn" then :yellow
                  end
          text = pan(text, @app.horizontal) unless @app.wrap
          line(text, color, selected: index == @app.highlight)
        end)
      end

      def prepare_rows(source, width)
        key = [source, width, @app.wrap]
        if @row_key != key
          @row_key = key
          @rows.clear
          @indexed = 0
        end
        source.events.drop(@indexed).each_with_index do |event, offset|
          index = @indexed + offset
          timestamp = event.time[11, 8] || ""
          prefix = if width >= 78
                     format("%6d  %-8s %-5s %-9s ", index + 1, timestamp, event.level.upcase[0, 5], event.phase[0, 9])
                   else
                     format("%6d  ", index + 1)
                   end
          message_lines = event.message.split("\n", -1)
          message_lines = [""] if message_lines.empty?
          message_lines.each_with_index do |message, line_index|
            pieces = @app.wrap ? wrap(message, [width - prefix.size, 2].max) : [message]
            pieces.each_with_index do |piece, piece_index|
              start = line_index == 0 && piece_index == 0 ? prefix : " " * prefix.size
              @rows << [index, start + piece]
            end
          end
        end
        @indexed = source.events.size
      end

      def wrap(text, limit)
        return [text] if @tui.text_width(text) <= limit

        result = []
        segment = +""
        count = 0
        text.each_grapheme_cluster do |character|
          width = @tui.text_width(character)
          if count + width > limit && !segment.empty?
            result << segment
            segment = +""
            count = 0
          end
          segment << character
          count += width
        end
        result << segment
      end

      def pan(text, columns)
        return text if columns == 0

        count = 0
        text.each_grapheme_cluster.with_index do |character, index|
          return text.grapheme_clusters.drop(index).join if count >= columns

          count += @tui.text_width(character)
        end
        ""
      end

      def fit(text, width)
        chunk = wrap(TUI.inline(text), width).first
        "#{chunk}#{" " * [width - @tui.text_width(chunk), 0].max}"
      end

      def draw_sidebar(area)
        instance = @app.focused_instance
        runs = @app.runs
        selected = runs.index(@app.run) || 0
        recent = runs.reverse
        start = [runs.size - selected - 9, 0].max
        lines = [line(" Instances  [Tab]", :yellow)]
        instances = @app.visible_instances
        position = instances.index(instance) || 0
        instances.drop([position - 4, 0].max).first(5).each do |candidate|
          status = @app.project.status(candidate)
          lines << line(" #{fit(candidate.name, 27)} #{status}", status_color(status), selected: candidate == instance)
        end
        lines += [line(""), line(" Run history  [ / ]", :yellow)]
        recent.drop(start).first(8).each do |entry|
          lines << line(" #{entry.label}", status_color(entry.status), selected: entry == @app.run)
        end
        lines += [line(""), line(" Phases", :yellow)]
        @app.run.phases.each do |phase, status|
          seconds = @app.run.timings[phase]
          lines << line(" #{fit(phase, 11)} #{status}#{seconds ? format("  %.2fs", seconds) : ""}", status_color(status))
        end
        sidebar, divider = split(area, :horizontal, [@tui.constraint_min(1), @tui.fixed(1)])
        panel(sidebar, lines)
        panel(divider, Array.new(area.height) { line("│", :dark_gray) })
      end

      def draw_setup(area)
        title = [" No Kitchen configuration found.", " Choose a starting point [↑/↓], then preview the file.", ""]
        recipes = Project::RECIPES.each_with_index.map { |name, index| line(" #{name}", :yellow, selected: index == @app.recipe) }
        preview = @app.project.preview(@app.recipe).lines.map { |text| line("   #{text.chomp}") }
        panel(area, title.map { |text| line(text) } + recipes + [line(""), line(" YAML preview", :cyan), *preview])
      end

      def draw_detail(area)
        title, lines = case @app.screen
                       when :brief
                         report = @app.brief || "Brief report unavailable for this run."
                         command = @app.diagnostic_command
                         guidance = [@app.guidance_summary, ("Check the current instance: #{command}" if command)].compact
                         lines = (guidance + report.lines).flat_map { |text| wrap(text.chomp, area.width - 1) }
                         ["Failed run · #{@app.focused_instance.name}", lines]
                       when :share_preview
                         lines = @app.share_preview.lines.flat_map { |text| wrap(text.chomp, area.width - 1) }
                         ["Copy failure brief", lines]
                       when :plan then ["Run preview", plan_lines]
                       when :actions then ["Instance actions", action_lines]
                       when :config then ["Instance configuration", @app.configuration]
                       when :release_status
                         ["Published artifact", @app.output.to_s.lines.flat_map { |text| wrap(text.chomp, area.width - 1) }]
                       when :compare then ["Run comparison", @app.compare]
                       else ["Kitchen output", @app.output.to_s.lines.map(&:chomp)]
                       end
        @app.limit_detail_scroll(lines.length)
        panel(area, [line(" #{title}", :yellow), line("─" * area.width, :dark_gray), *Array(lines.slice(@app.offset, area.height - 2)).map { |text| line(" #{text}") }])
      end

      def plan_lines
        plan = @app.plan
        action = plan[:action]
        lines = ["Action: #{action}", "Targets (#{plan[:targets].size}):"]
        lines.concat(plan[:targets].map { |target| "  #{target}" })
        lines << ""
        if action == "test"
          cleanup = CLEANUP[plan[:cleanup]]
          lines << "Phases: clean up, create, converge, setup, verify#{cleanup == "never" ? "" : ", destroy"}"
          lines << "Concurrency: #{plan[:concurrency]}  [+/-] Change"
          lines << "Cleanup after the test: #{cleanup}  [d] Change"
          lines << "Kitchen first destroys any existing selected instances."
        end
        lines << @app.project.command_preview(action, plan[:targets], @app.plan_options)
        lines
      end

      def action_lines
        instance = @app.focused_instance
        error = @app.run&.failed_event
        lines = ["Target: #{instance.name}"]
        lines << "Failed phase: #{error.phase} · #{error.message.lines.first&.strip}" if error
        lines << "Last recorded action: #{instance.last_action || "none"}"
        if (probe = @app.last_probe(instance))
          lines << "Last probe: #{probe}"
        else
          lines << "Reachability unknown. Press [p] to check driver and transport."
        end
        lines << ""
        { "v" => "verify", "c" => "converge", "l" => "login", "d" => "doctor" }.each do |key, command|
          lines << "[#{key}] #{@app.project.command_preview(command, [instance.name])}"
        end
        lines << "[r] Published artifact and scan status" if instance.release_status_supported?
        lines
      end

      def draw_footer(area)
        message = if @app.prompt
                    label = @app.prompt[:label] || @app.prompt[:kind].capitalize
                    input = " #{label}: #{@app.prompt[:text]}▏"
                    input << " [Enter] Apply   [Esc] Cancel" unless @app.screen == :release_status
                    input
                  else
                    " #{@app.notice}"
                  end
        keys = case @app.screen
               when :matrix
                 [" [↑↓] Select   [Space] Mark   [/] Filter   [Enter] Test   [l] Failed logs   [a] Actions   [i] Config",
                  " Filter: suite:NAME platform:NAME status:STATE   [g] Reload   [x] Last failed command output   [q] Quit"]
               when :log
                 [" [↑↓ / PgUp / PgDn] Scroll   [/] Search   [n/N] Match   [e/E] Error   [p/P] Phase   [f] First error",
                  " [ / ] Failures   [t] Follow   [z] Maximise   [b] Brief   [c] Compare   [a] Actions   [i] Config   [Tab] Instance   [Esc] Matrix"]
               when :brief
                 [" [Enter] Full log at failure   [↑↓] Scroll   [ / ] Failures",
                  " [d] Copy doctor command   [r] Copy run ID   [s] Preview shareable brief   [Esc] Matrix"]
               when :share_preview
                 [" [Enter] Copy brief   [↑↓] Scroll   [Esc] Back"]
               when :release_status
                 if @app.prompt
                   [" [Enter] Apply   [Esc] Cancel"]
                 elsif @app.release_filters_available?
                   [" [s] Severity [m] Min score [d] Date", " [x] Reset [↑↓] Scroll [Esc] Back"]
                 else
                   [" [↑↓ / PgUp / PgDn] Scroll   [Esc] Back"]
                 end
               when :plan then [" [y] Run   [↑↓] Scroll   [Esc] Back"]
               when :setup then [" [↑↓] Recipe   [Enter] Write configuration   [q] Quit"]
               else [" [↑↓ / PgUp / PgDn] Scroll   [Esc] Back"]
               end
        panel(area, [line(message, :yellow), *keys.map { |text| line(text, :gray) }])
      end

      def status_color(status)
        case status
        when "Failed" then :light_red
        when "Passed", "Running" then :cyan
        else :gray
        end
      end
    end
  end
end
