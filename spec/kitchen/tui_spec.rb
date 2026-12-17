# frozen_string_literal: true

require_relative "../spec_helper"
require "tmpdir"
require "timeout"
require "kitchen/tui"
require "kitchen/cli"

describe Kitchen::TUI do
  before do
    @root = Dir.mktmpdir
    @path = File.join(@root, "kitchen.yml")
    @loader = Kitchen::Loader::YAML.new(project_config: @path, global_config: File.join(@root, "global.yml"))
    @project = Kitchen::TUI::Project.new(@loader, root: @root)
    @app = Kitchen::TUI.new(@loader, project: @project)
  end

  after do
    @project.close
    FileUtils.remove_entry(@root)
  end

  def complete_setup
    @app.handle("down")
    @app.handle("enter")
    @project.instances.first
  end

  def emit(path, message, id: "previous", level: "info", phase: "verify", time: "2026-12-03T12:00:00Z", action: "example", instance: "default-local", test_outcome: nil)
    event = { instance:, kitchen_run_id: id, instance_session_id: "same-vm", timestamp: time,
              action: phase, action_id: action, level:, message:, test_outcome: }
    File.open(path, "a") { |file| file.puts(JSON.generate(event)) }
  end

  def capture(width, height)
    RatatuiRuby.init_test_terminal(width, height, "fullscreen")
    tui = RatatuiRuby::TUI.new
    view = Kitchen::TUI::View.new(@app)
    tui.draw { |frame| view.draw(tui, frame) }
    RatatuiRuby.get_buffer_content
  ensure
    RatatuiRuby.restore_terminal
  end

  it "previews a core recipe and does not overwrite an existing project" do
    assert_equal :setup, @app.screen
    assert_includes capture(100, 35), "YAML preview"
    assert_equal "default-local", complete_setup.name
    before = File.read(@path)
    assert_match(/already exists/, @project.write_config(0))
    assert_equal before, File.read(@path)
  end

  it "passes confirmed names literally to Kitchen test" do
    targets = ["-tls[prod]", "suite|test"]
    @project.stubs(:instances).returns(targets.map { |name| stub(name: name) })
    Kitchen::TUI::Project::Job.expects(:new).with do |action, names, argv, root|
      action == "test" && names == targets && root == @root &&
        argv.drop(2) == ["test", "--no-log-overwrite", "--exact", "--", *targets]
    end

    assert @project.start("test", targets, ["--no-log-overwrite"])
  end

  it "opens the driver report from the instance actions menu" do
    instance = complete_setup
    instance.stubs(:release_status_supported?).returns(true)
    @app.handle("a")
    assert_includes capture(72, 25), "[r] Published artifact and scan status"

    @project.expects(:start).with("publish status", [instance.name], ["--artifact-id=ami-12345678", "--json"]).returns(true)
    @app.handle("r")
    "ami-12345678".each_char { |char| @app.handle(char) }
    @app.handle("enter")

    report = {
      artifact: { id: "ami-12345678", type: "AMI", visibility: "private" },
      scan: { status: "completed", completed_at: "2026-12-10T11:34:44.598Z" },
      findings: [{
        id: "CVE-2026-1234", severity: "high", score: 7.2, score_source: "example",
        first_observed_at: "2026-12-10T11:28:33Z", updated_at: "2026-12-10T11:30:00Z",
        package_group: "dbus", affected_packages: ["dbus"], fix_available: true
      }],
    }
    @project.stubs(:reap).returns(["publish status", stub(success?: true), JSON.generate(report)])
    @app.refresh
    assert_equal :release_status, @app.screen
    assert_equal report, @app.release_report
    assert_includes capture(55, 18), "Published artifact"
    assert_includes capture(55, 18), "Scan: completed"
    assert_includes capture(55, 18), "Upgrade dbus"
  end

  it "filters release findings by severity, minimum score and UTC first-observed date before grouping" do
    complete_setup
    report = {
      artifact: { id: "ami-12345678" },
      scan: { status: "completed" },
      findings: [
        { id: "CVE-2026-1001", severity: "high", score: 6.6, first_observed_at: "2026-12-10T00:00:00Z", package_group: "dbus" },
        { id: "CVE-2026-1002", severity: "critical", score: 9, first_observed_at: "2026-12-10T00:30:00+01:00", package_group: "glibc" },
        { id: "CVE-2026-1003", severity: "high", score: 0.0, first_observed_at: "2026-12-10T02:00:00Z", package_group: "dbus" },
        { id: "CVE-2026-1004", severity: "medium", score: 8, package_group: "expat" },
        { id: "CVE-2026-1005", severity: "high", first_observed_at: "2026-12-10T02:00:00Z", package_group: "dbus" },
      ],
    }
    @project.stubs(:reap).returns(["publish status", stub(success?: true), JSON.generate(report)])
    @app.refresh
    assert_includes capture(36, 18), "[s] Severity [m] Min score [d] Date"

    @app.handle("s")
    assert_includes @app.output, "Showing 4 of 5 findings"
    refute_includes @app.output, "expat"
    @app.handle("s")
    assert_includes @app.output, "5 findings across 3 package groups"
    @app.handle("s")

    @app.handle("m")
    assert_includes capture(36, 18), "[Enter] Apply   [Esc] Cancel"
    ["6", ".", "6", "enter"].each { |key| @app.handle(key) }
    assert_includes @app.output, "Showing 2 of 5 findings"
    assert_includes @app.output, "CVE-2026-1001 (6.6)"
    refute_includes @app.output, "CVE-2026-1005"

    @app.handle("d")
    "2026-12-10".each_char { |key| @app.handle(key) }
    @app.handle("enter")
    assert_includes @app.output, "Showing 1 of 5 findings"
    assert_includes @app.output, "1 finding across 1 package group"
    refute_includes @app.output, "glibc"

    @app.handle("d")
    10.times { @app.handle("backspace") }
    "2026-02-30".each_char { |key| @app.handle(key) }
    @app.handle("enter")
    assert_match(/Enter a valid UTC date/, @app.notice)
    assert_includes @app.output, "Showing 1 of 5 findings"

    @app.handle("d")
    10.times { @app.handle("backspace") }
    "2026-12-11".each_char { |key| @app.handle(key) }
    @app.handle("enter")
    assert_includes @app.output, "No findings match the filters."
    assert_equal report, @app.release_report

    @app.handle("x")
    assert_includes @app.output, "5 findings across 3 package groups"
  end

  it "renders fixes with unknown packages" do
    complete_setup
    report = { artifact: { id: "test" }, scan: { status: "completed" },
               findings: [{}, { affected_packages: nil }, { affected_packages: [] }].map do |fields|
                 fields.merge(severity: "high", fix_available: true)
               end }
    @project.stubs(:reap).returns(["publish status", stub(success?: true), JSON.generate(report)])
    @app.refresh
    assert_equal report, @app.release_report
    assert_includes @app.output, "Upgrade the affected packages"
  end

  %w{pending unavailable}.each do |status|
    it "distinguishes #{status} results from an empty scan" do
      complete_setup
      report = { artifact: { id: "test" }, scan: { status: "completed", findings_status: status }, findings: nil }
      @project.stubs(:reap).returns(["publish status", stub(success?: true), JSON.generate(report)])
      @app.refresh
      assert_includes @app.output, status
    end
  end

  it "reads the full release report from a subprocess apart from diagnostics" do
    output = "x" * 131_073
    command = 'warn "driver diagnostic"; print "x" * 131_073'
    job = Kitchen::TUI::Project::Job.new("publish status", [], [RbConfig.ruby, "-e", command], Dir.pwd)
    result = Timeout.timeout(5) do
      loop do
        completed = job.poll
        break completed if completed

        sleep 0.01
      end
    end

    assert result[1].success?
    assert_equal output, result[2]
  end

  it "shows a final cleanup failure in the brief and jumps to its event in full logs" do
    instance = complete_setup
    path = instance.structured_log_path
    emit(path, "Testing <default-local>", phase: "", test_outcome: "running")
    emit(path, "Finished testing <default-local> (1s).", phase: "")

    @project.refresh_histories
    assert_equal "Recorded", @project.runs(instance).last.status

    emit(path, "Final destroy hook failed", phase: "test", level: "error", test_outcome: "failed")
    emit(path, "Test passed on instance <default-local>.", id: "later", phase: "test", test_outcome: "passed")
    @app.refresh

    assert_equal "Passed", @project.runs(instance).last.status
    @app.handle("l")
    assert_equal "previous", @app.run_id
    assert_includes capture(100, 35), "Result: FAIL"
    assert_includes capture(100, 35), "Final destroy hook failed"
    @app.handle("enter")
    assert_equal :log, @app.screen
    assert_equal "Final destroy hook failed", @app.run.failed_event.message
  end

  it "pins the failed invocation when the same VM produces newer output" do
    instance = complete_setup
    path = instance.structured_log_path
    emit(path, "Verify failed on instance <default-local>.", level: "error")
    emit(path, "✓ first control\n× second control\n")
    @project.history(instance).refresh
    @app.handle("l")
    assert_equal "previous", @app.run_id
    assert_equal({ "first control" => "passed", "second control" => "failed" }, @app.run.checks)

    emit(path, "Verifying <default-local>...", id: "latest")
    @project.history(instance).refresh
    @app.refresh
    assert_equal "previous", @app.run_id
    assert_equal :brief, @app.screen
    @app.handle("enter")
    refute_includes capture(150, 43), "Run history"
    assert_includes capture(215, 64), "Run history"
    @app.handle("t")
    assert_equal "latest", @app.run_id
    @app.handle("up")
    emit(path, "More live output", id: "latest")
    @project.history(instance).refresh
    assert_equal 1, @app.pending_events
  end

  it "offers an exact target and requires confirmation before launching" do
    instance = complete_setup
    @app.handle(" ")
    @app.handle("enter")
    assert_equal [instance.name], @app.plan[:targets]
    assert_nil @project.job
    @app.handle("d")
    assert_includes @app.plan_options, "never"
    @app.handle("esc")
    assert_nil @project.job
    exact = Regexp.new(Kitchen::TUI::Project.selector(["a.*", "target"]))
    assert exact.match?("a.*")
    assert exact.match?("target")
    refute exact.match?("a different host")
    refute exact.match?("other-target")
  end

  it "reloads a replaced log and waits for an incomplete record to finish" do
    instance = complete_setup
    path = instance.structured_log_path
    emit(path, "old")
    history = @project.history(instance)
    history.refresh
    assert_equal ["previous"], history.runs.keys
    File.write(path, '{"kitchen_run_id":"fresh","message":"new"}')
    history.refresh
    assert_empty history.runs
    File.open(path, "a") { |file| file.write("\n") }
    history.refresh
    assert_equal ["fresh"], history.runs.keys
  end
  def type(text)
    text.each_char { |key| @app.handle(key) }
    @app.handle("enter")
  end

  def tick
    @app.instance_variable_set(:@next_refresh, nil)
    @app.refresh
  end

  def failed_history
    instance = complete_setup
    path = instance.structured_log_path
    emit(path, "Preparing old", phase: "converge", action: "first")
    emit(path, "Chef Infra Client finished, 2/10 resources updated", phase: "converge", action: "first")
    emit(path, "Chef Infra Client finished, 0/10 resources updated", phase: "converge", action: "second")
    emit(path, "Finished converging <default-local> (1s).", phase: "converge", time: "2026-12-03T12:00:02Z")
    emit(path, "FAIL check TLS\nPASS check http\n", level: "warn")
    emit(path, "Verify failed on instance <default-local>.", level: "error")
    emit(path, "Preparing next", id: "new", phase: "converge")
    emit(path, "Finished converging <default-local> (2s).", id: "new", phase: "converge", time: "2026-12-03T12:00:04Z")
    emit(path, "PASS check TLS\nFAIL check http\n", id: "new", level: "warn")
    emit(path, "This is a long line: #{"世界 " * 250} needles", id: "new", level: "error")
    emit(path, "Verify failed on instance <default-local>.", id: "new", level: "error")
    @project.history(instance).refresh
    instance
  end

  it "filters by status, suite, platform, and plain text and shows effective plugin configuration" do
    complete_setup
    assert_includes capture(75, 24), "Ready"
    @app.handle("/")
    type("suite:default platform:local status:Ready local")
    assert_equal ["default-local"], @app.visible_instances.map(&:name)
    @app.handle("i")
    text = capture(100, 35)
    assert_includes text, "Driver: Dummy"
    assert_includes text, "Configuration sources"
    @app.handle("down")
    @app.handle("page_down")
    @app.handle("page_up")
    @app.handle("up")
    @app.handle("esc")
    @app.handle("/")
    @app.filter.size.times { @app.handle("backspace") }
    type("suite:other")
    assert_empty @app.visible_instances
    assert_includes capture(100, 30), "No matching instances"
    @app.handle("/")
    @app.handle("ctrl+c")
    assert_nil @app.prompt
    @app.handle("g")
    assert_equal :matrix, @app.screen
  end

  it "navigates thousands of log rows, compares check changes and preserves the phase failure" do
    instance = failed_history
    2_200.times { |i| emit(instance.structured_log_path, "Additional diagnostic #{i}", id: "new") }
    emit(instance.structured_log_path, "continuation", id: "new")
    @project.history(instance).refresh
    @app.handle("l")
    @app.handle("enter")
    narrow = capture(95, 42)
    assert_includes narrow, "Paused"
    @app.handle("[")
    assert_equal "previous", @app.run_id
    @app.handle("[")
    assert_match(/No earlier/, @app.notice)
    @app.handle("]")
    assert_equal "new", @app.run_id
    @app.handle("]")
    assert_match(/No newer/, @app.notice)
    @app.handle("c")
    assert_includes capture(150, 40), "Run comparison"
    comparison = @app.compare.join("\n")
    assert_includes comparison, "check TLS: failed -> passed"
    assert_includes comparison, "converge: 2.00s -> 4.00s"
    assert_includes comparison, "repeat converge: no resource changes"
    @app.handle("esc")
    @app.handle("w")
    @app.handle("/")
    type("needles")
    assert_equal 3, @app.highlight
    @app.handle("n")
    @app.handle("N")
    @app.handle("e")
    @app.handle("E")
    @app.handle("p")
    @app.handle("P")
    @app.handle("f")
    @app.handle("page_down")
    @app.handle("page_up")
    @app.handle("end")
    assert_includes capture(64, 25), "Additional diagnostic 2199"
    @app.handle("home")
    @app.handle("w")
    @app.handle("right")
    @app.handle("left")
    @app.handle("tab")
    @app.handle("back_tab")
    @app.handle("z")
    refute_includes capture(215, 65), "Run history"
    @app.handle("esc")
    assert_equal :matrix, @app.screen
  end

  it "runs recovery and diagnostic commands against the current instance and displays their output" do
    instance = failed_history
    @app.handle("l")
    @app.handle("enter")
    @app.handle("a")
    assert_includes capture(135, 25), "Reachability unknown"
    @app.handle("v")
    assert_includes capture(95, 22), "Action: verify"
    @project.expects(:start).with("verify", [instance.name], %w{--no-log-overwrite --no-color}).returns(true)
    @app.handle("y")
    assert_equal :log, @app.screen
    @app.handle("a")
    @app.handle("c")
    assert_equal "converge", @app.plan[:action]
    @app.handle("esc")
    @project.expects(:start).with("list", [instance.name], %w{--probe --json --no-log-overwrite}).returns(true)
    @app.handle("p")
    @project.stubs(:job).returns(Struct.new(:action, :targets).new("list", [instance.name]))
    status = stub(success?: true)
    @project.expects(:reap).returns(["list", status, '[{"status":{"state":"running","transport_probe":{"state":"reachable"}}}]'])
    tick
    assert_includes capture(90, 25), "Transport: reachable"
    @project.unstub(:job)
    @app.handle("esc")
    @app.handle("a")
    assert_includes capture(125, 25), "Last probe: Driver: running"
    @app.handle("esc")
    @app.handle("i")
    @project.expects(:start).with("doctor", [instance.name], %w{--no-log-overwrite --no-color}).returns(true)
    @app.handle("d")
    @project.expects(:reap).returns(["doctor", status, "Doctor result"])
    tick
    assert_includes capture(90, 25), "Doctor result"
  end

  it "uses the Kitchen executable for selected instances and reaps their result" do
    instance = complete_setup
    refute @project.start("verify", ["name-that-is-missing"])
    assert @project.start("verify", [instance.name], %w{--no-log-overwrite --no-color})
    refute @project.start("verify", [instance.name])
    assert_equal "Running", @project.status(instance)
    assert_includes capture(100, 30), "Running verify"
    @app.handle("q")
    assert_match(/finish before quitting/, @app.notice)
    result = nil
    Timeout.timeout(10) do
      until (result = @project.reap)
        sleep 0.02
      end
    end
    assert result[1].success?, result[2]
    assert_match(/Finished verifying/, result[2])
    assert_nil @project.job
  end

  it "keeps the renderer out of non-interactive dispatch and handles a minimal viewport" do
    Kernel.expects(:require).with("ratatui_ruby").never
    Kitchen::CLI.expects(:interactive_terminal?).returns(false)
    assert_raises(Kitchen::UserError) { Kitchen::CLI.start(["tui"]) }
    assert_includes capture(30, 9), "Enlarge the terminal"
  end

  it "restores terminal ownership for a login and resumes the viewer afterwards" do
    instance = failed_history
    terminal = mock
    terminal.stubs(:draw)
    key = RatatuiRuby::Event::Key
    terminal.expects(:poll_event).times(4).returns(
      key.new(code: "l"), key.new(code: "a"), key.new(code: "l"), key.new(code: "c", modifiers: ["ctrl"])
    )
    RatatuiRuby.expects(:run).twice.yields(terminal)
    @project.expects(:login).with(instance).returns(true)
    @app.call
    assert_equal "Login ended", @app.notice
  end

  it "preserves both logs for every instance when recovery login fails" do
    config = YAML.safe_load(@project.preview(1))
    config.fetch("suites") << { "name" => "other" }
    File.write(@path, YAML.dump(config))
    @project.refresh
    instances = @project.instances
    assert_equal 2, instances.size

    paths = instances.flat_map { |instance| [instance.log_path, instance.structured_log_path] }
    paths.each { |path| emit(path, "Saved run") }

    _, error = capture_subprocess_io { refute @project.login(instances.first) }
    assert_includes error, "has not yet been created"
    paths.each { |path| assert_includes File.read(path), "Saved run", path }
  end

  it "closes both reader-side log handles before discarding the instance collection" do
    instance = complete_setup
    instance.logger.logdev.close
    instance.logger.structured_logdev.close
    instance.logger.logdev.expects(:close)
    instance.logger.structured_logdev.expects(:close)
    @project.close
    assert_empty @project.instances
  end

  it "previews the exact share text and keeps raw errors and unrelated guidance out" do
    instance = complete_setup
    path = instance.structured_log_path
    run = "aabbccdd-0011-4233-8455-aabbccddeeff"
    action = "11223344-aabb-4ccd-8899-001122334455"
    emit(path, "secret@example.test", id: run, action:, phase: "converge", level: "error")
    File.open(path, "a") do |file|
      event = { instance: "other", kitchen_run_id: run, action_id: action, action: "converge",
                event_type: "log", level: "error", message: "Converge failed on instance <default-local>.",
                failure_guidance: "vm_cleanup" }
      file.puts(JSON.generate(event))
      file.puts(JSON.generate(event.merge(instance: "default-local", failure_guidance: "ssh_connection")))
    end
    @project.history(instance).refresh

    @app.handle("l")
    assert_equal :brief, @app.screen
    assert_includes @app.guidance_summary, "SSH session"
    assert_equal 2, @app.run.events.size
    run_output, = capture_io { @app.handle("r") }
    assert_equal "\e]52;c;#{Base64.strict_encode64(run)}\a", run_output
    @app.handle("s")
    assert_equal :share_preview, @app.screen
    assert_includes @app.share_preview, "Failed phase: converge"
    assert_includes @app.share_preview, "kitchen doctor --exact -- default-local"
    refute_includes @app.share_preview, "secret@example.test"
    copy_output, = capture_io { @app.handle("enter") }
    assert_equal "\e]52;c;#{Base64.strict_encode64(@app.share_preview)}\a", copy_output
  end

  it "opens the CLI-format brief and jumps to the same failure in the full log" do
    failed_history
    @app.handle("l")
    assert_equal :brief, @app.screen
    assert_equal "new", @app.run_id
    text = capture(100, 30)
    assert_includes text, "Result: FAIL"
    assert_includes text, "[Enter] Full log at failure"
    assert_includes text, "default-local: FAIL (verify)"
    @app.handle("[")
    assert_equal "previous", @app.run_id
    assert_includes capture(100, 30), "Kitchen run previous"
    @app.handle("]")
    @app.handle("enter")
    assert_equal :log, @app.screen
    assert_equal "new", @app.run_id
    assert_equal 3, @app.highlight
    assert_includes capture(110, 30), "This is a long line:"
    @app.handle("b")
    assert_equal :brief, @app.screen
    @app.handle("esc")
    assert_equal :matrix, @app.screen
  end

  it "opens a retained failure after the ordinary instance log has been overwritten" do
    instance = complete_setup
    emit(instance.structured_log_path, "Finished verifying <default-local> (1s).", id: "latest", time: "2026-12-03T12:02:00Z")
    archived = "b61417d2-207c-4a3a-bc97-93cd53c9ec91"
    directory = File.join(@root, ".kitchen", "logs", "runs", archived)
    FileUtils.mkdir_p(directory)
    events = File.join(directory, "events.ndjson")
    emit(events, "Verify failed on instance <other>.", id: archived, level: "error", instance: "other")
    emit(events, "TLS listener is closed", id: archived, level: "error")
    emit(events, "Verify failed on instance <default-local>.", id: archived, level: "error")
    File.write(File.join(directory, "run.json"), JSON.generate({
      "run_id" => archived, "command" => "test", "selector" => "all", "started_at" => "2026-12-03T12:00:00Z", "result" => "failed"
    }))
    @app.refresh
    @app.handle("l")
    assert_equal :brief, @app.screen
    assert_equal archived, @app.run_id
    assert_includes capture(100, 30), "Error: TLS listener is closed"
    @app.handle("enter")
    assert_equal 0, @app.highlight
    assert_includes capture(100, 30), "TLS listener is closed"
    assert_equal 2, @app.run.events.size
  end

  it "opens the ordinary full log when the instance has no failed run" do
    instance = complete_setup
    emit(instance.structured_log_path, "Finished testing <default-local> (1s).")
    @project.refresh_histories
    @app.handle("l")
    assert_equal :log, @app.screen
    assert_includes capture(100, 30), "Finished testing"
  end

end
