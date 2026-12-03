# frozen_string_literal: true

require_relative "../spec_helper"
require "json"
require "open3"
require "rbconfig"
require "tmpdir"
require "kitchen"

describe "Kitchen run reports" do
  before do
    @project = Dir.mktmpdir
    @sidecar = File.join(@project, "run.json")
    @log_root = File.join(@project, ".kitchen", "logs")
    @bin = File.expand_path("../../bin/kitchen", __dir__)
    write_config
  end

  after do
    FileUtils.remove_entry(@project)
  end

  def write_config(fail: false)
    File.write(File.join(@project, "kitchen.yml"), <<~YAML)
      driver: {name: dummy}
      transport: {name: dummy}
      provisioner: {name: dummy}
      verifier: {name: dummy, fail: #{fail}}
      platforms: [{name: localhost}, {name: other}]
      suites: [{name: default}]
    YAML
  end

  # The process boundary is part of these tests: run IDs, stdout, stderr and
  # exit status must be observed in a fresh invocation. Record its coverage
  # without formatting a second report into the captured output.
  def coverage_arguments
    return [] unless defined?(SimpleCov) && SimpleCov.coverage_running?

    ["-rsimplecov", "-e", <<~RUBY]
      executable = ARGV.shift
      SimpleCov.external_at_exit = true
      SimpleCov.start do
        root File.dirname(executable, 2)
        command_name "run report child \#{Process.pid}"
        enable_coverage :branch
      end
      at_exit { SimpleCov.result }
      load executable
    RUBY
  end

  def kitchen(*argv, env: {})
    config_env = {
      "KITCHEN_GLOBAL_YAML" => File.join(@project, "absent-global.yml"),
      "KITCHEN_LOCAL_YAML" => File.join(@project, "absent-local.yml"),
      "KITCHEN_YAML" => File.join(@project, "kitchen.yml"),
      "KITCHEN_RETAIN_RUNS" => nil,
    }
    Open3.capture3(config_env.merge(env), RbConfig.ruby, *coverage_arguments, @bin, *argv, chdir: @project)
  end

  def capture_run(*argv, action: "test", env: {})
    stdout, stderr, status = kitchen(action, *argv, "--run-id-file", @sidecar, env:)
    [stdout, stderr, status, JSON.parse(File.read(@sidecar))]
  end

  it "writes readable metadata without changing command output or exit status" do
    baseline = kitchen("test", "default-localhost", "--destroy", "invalid")
    output, errors, status, metadata = capture_run("default-localhost", "--destroy", "invalid")
    refute status.success?
    assert_equal [baseline[0], baseline[1], baseline[2].exitstatus], [output, errors, status.exitstatus]
    assert_equal %w{run_id started_at command selector}, metadata.keys
    assert_match(/\A[0-9a-f-]{36}\z/, metadata.fetch("run_id"))
    assert_match(/Z\z/, metadata.fetch("started_at"))
    assert_equal "test", metadata.fetch("command")
    assert_equal "default-localhost", metadata.fetch("selector")
    refute Dir.exist?(File.join(@log_root, "runs"))
  end

  it "selects an exact invocation across targets and prints a brief failed result" do
    write_config(fail: true)
    _, _, failed, first = capture_run("all")
    refute failed.success?
    write_config
    _, _, passed, second = capture_run("all", "--no-log-overwrite")
    assert passed.success?
    refute_equal first["run_id"], second["run_id"]

    text, stderr, status = kitchen("logs", "all", "--run-id", first["run_id"], "--format", "brief")
    assert status.success?, stderr
    assert_includes text, "Result: FAIL"
    assert_includes text, "default-localhost: FAIL (verify)"
    assert_includes text, "default-other: FAIL (verify)"
    refute_includes text, second["run_id"]

    json, stderr, status = kitchen("logs", "default-localhost", "--run-id", second["run_id"], "--format", "ndjson")
    assert status.success?, stderr
    events = json.lines.map { |line| JSON.parse(line) }
    assert_operator events.size, :>, 1
    assert_equal [second["run_id"]], events.map { |event| event["kitchen_run_id"] }.uniq
    assert_equal ["default-localhost"], events.map { |event| event["instance"] }.uniq

    text, stderr, status = kitchen("logs", "default-localhost", "--format", "brief")
    assert status.success?, stderr
    assert_includes text, "Result: PASS"
    assert_includes text, second["run_id"]
  end

  it "keeps only the latest completed run and last failure when retention is enabled" do
    write_config(fail: true)
    _, _, failed, first = capture_run("default-localhost", "--retain-runs")
    refute failed.success?
    write_config
    _, _, passed, middle = capture_run("default-localhost", "--retain-runs", action: "verify")
    assert passed.success?
    _, _, passed, latest = capture_run("default-localhost", env: { "KITCHEN_RETAIN_RUNS" => "true" })
    assert passed.success?

    root = File.join(@log_root, "runs")
    assert_equal [first["run_id"], latest["run_id"]].sort, Dir.children(root).reject { |name| name == ".lock" }.sort
    refute Dir.exist?(File.join(root, middle["run_id"]))
    text, stderr, status = kitchen("logs", "all", "--run-id", first["run_id"], "--format", "brief")
    assert status.success?, stderr
    assert_includes text, "Result: FAIL"
    assert_includes text, "default-localhost: FAIL (verify)"
    assert_includes text, "events.ndjson"

    _, _, status = kitchen("logs", "all", "--run-id", middle["run_id"], "--format", "brief")
    refute status.success?
    write_config(fail: true)
    _, _, status, newer_failure = capture_run("default-localhost", "--retain-runs")
    refute status.success?
    assert_equal [newer_failure["run_id"]], Dir.children(root).reject { |name| name == ".lock" }
  end

  it "keeps exact lookups exact when the requested ID does not exist" do
    _, _, status, _ = capture_run
    assert status.success?
    output, stderr, status = kitchen("logs", "all", "--run-id", "absent", "--format", "brief")
    refute status.success?
    assert_empty output
    assert_includes stderr, "No structured logs found for Kitchen run absent"

    _, stderr, status = kitchen("logs", "--format", "brief", "--follow")
    refute status.success?
    assert_includes stderr, "Run reports cannot be combined with --follow"
  end
end
