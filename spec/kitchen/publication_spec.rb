# SPDX-License-Identifier: Apache-2.0

require_relative "../spec_helper"
require "open3"
require "json"
require "yaml"
require "kitchen/state_file"

describe "Artifact publication across Kitchen invocations" do
  before do
    @root = Dir.mktmpdir
    @project = File.join(@root, "kitchen.yml")
    @driver = File.join(@root, "fixture.rb")
    File.write(@driver, <<~'DRIVER')
      require "kitchen/driver/dummy"

      class Kitchen::Driver::Dummy
        def package(state)
          File.write("exported", state.fetch(:my_id))
        end

        def publish(state)
          File.write("published", state.fetch(:my_id))
        end
      end
    DRIVER
    @config = %w{driver transport provisioner verifier}.to_h { |key| [key, { "name" => "dummy" }] }
    @config["platforms"] = [{ "name" => "local" }, { "name" => "other" }]
    @config["suites"] = [{ "name" => "demo" }]
  end

  after do
    FileUtils.remove_entry(@root)
  end

  def kitchen(*args)
    File.write(@project, YAML.dump(@config))
    env = { "KITCHEN_YAML" => @project, "KITCHEN_GLOBAL_YAML" => File.join(@root, "global.yml"),
            "KITCHEN_LOCAL_YAML" => File.join(@root, "local.yml"), "KITCHEN_LOG_OVERWRITE" => nil }
    Open3.capture3(env, RbConfig.ruby, "-I#{File.expand_path("../../lib", __dir__)}", "-r", @driver,
      File.expand_path("../../bin/kitchen", __dir__), *args, chdir: @root)
  end

  def state
    YAML.safe_load_file(File.join(@root, ".kitchen", "demo-local.yml"))
  end

  it "preserves every instance log on successful and failed status queries" do
    assert kitchen("verify", "demo-local").last.success?
    assert kitchen("destroy", "demo-local").last.success?
    directory = File.join(@root, ".kitchen", "logs")
    FileUtils.mkdir_p(directory)
    logs = %w{local other}.product(%w{log ndjson}).to_h do |platform, extension|
      path = File.join(directory, "demo-#{platform}.#{extension}")
      File.write(path, "original #{platform} #{extension}")
      [path, File.binread(path)]
    end
    command = %w{publish status}
    options = %w{--artifact-id=test --json}
    refute kitchen(*command, "demo-local", *options).last.success?
    logs.each { |path, original| assert_equal original, File.binread(path) }
    File.open(@driver, "a") do |file|
      file.write(<<~'DRIVER')
        class Kitchen::Driver::Dummy
          def release_status(id)
            info("reading artifact")
            raise Kitchen::UserError, "lookup failed" if id == "fail"

            { artifact: { id: id }, scan: { status: "completed" },
              findings: [{ severity: "high", score: 0.0, fix_available: true, affected_packages: nil }] }
          end
        end
      DRIVER
    end
    %w{missing demo}.each do |target|
      refute kitchen(*command, target, *options).last.success?
    end
    refute kitchen(*command, "demo-local", "--artifact-id=fail").last.success?
    stdout, stderr, status = kitchen(*command, "demo-local", *options, "--no-log-overwrite")
    assert status.success?, stderr
    assert_includes stderr, "reading artifact"
    assert_equal 0.0, JSON.parse(stdout).fetch("findings").first.fetch("score")
    output, error, status = kitchen(*command, "demo-local", "--artifact-id=test")
    assert status.success?, error
    assert_includes output, "Upgrade the affected packages"
    logs.each { |path, original| assert_equal original, File.binread(path) }
  end

  it "excludes publication and verification while another process owns the source" do
    assert kitchen("verify", "demo-local").last.success?
    Kitchen::StateFile.new(@root, "demo-local").with_publication_lock do
      %w{publish verify build create converge setup destroy}.each do |command|
        _, error, status = kitchen(command, "demo-local")
        refute status.success?
        assert_includes error, "already running"
      end
    end
    refute File.exist?(File.join(@root, "published"))
    assert kitchen("publish", "demo-local").last.success?
  end

  it "invalidates a pass durably before an interrupted reconverge" do
    assert kitchen("verify", "demo-local").last.success?
    original = state
    File.open(@driver, "a") do |file|
      file.write(<<~'PROVISIONER')
        require "kitchen/provisioner/dummy"
        class Kitchen::Provisioner::Dummy
          def call(state)
            File.write("changed", state.fetch(:my_id))
            exit! 37
          end
        end
      PROVISIONER
    end

    assert_equal 37, kitchen("converge", "demo-local").last.exitstatus
    assert_equal original.fetch("my_id"), File.read(File.join(@root, "changed"))
    history = %w{last_action last_attempted_action last_action_id instance_session_id last_kitchen_run_id}
    assert_equal original.values_at(*history), state.values_at(*history)
    refute kitchen("publish", "demo-local").last.success?
    refute File.exist?(File.join(@root, "published"))
    assert kitchen("verify", "demo-local").last.success?
    assert kitchen("publish", "demo-local").last.success?
  end

  it "rejects a concurrent snapshot export and releases the lock for subsequent actions" do
    assert kitchen("verify", "demo-local").last.success?
    original = state
    export = %w{snapshot export demo-local}
    Kitchen::StateFile.new(@root, "demo-local").with_publication_lock do
      _, error, status = kitchen(*export)
      refute status.success?
      assert_includes error, "already running"
      refute File.exist?(File.join(@root, "exported"))
    end
    assert kitchen(*export).last.success?
    assert_equal original.fetch("my_id"), File.read(File.join(@root, "exported"))
    assert_equal original, state
    assert kitchen("publish", "demo-local").last.success?
    assert kitchen("destroy", "demo-local").last.success?
  end

  it "resumes a pending capture after a driver vetoes cleanup without changing the source" do
    File.open(@driver, "a") do |file|
      file.write(<<~'DRIVER')
        class Kitchen::Driver::Dummy
          def publish(state)
            unless File.exist?("receipt")
              File.write("receipt", state.fetch(:last_action_id))
              raise Kitchen::ActionFailed, "HTTP 503 after acceptance"
            end
            raise "different verification" unless File.read("receipt") == state.fetch(:last_action_id)

            File.rename("receipt", "published")
          end

          def destroy(state)
            raise Kitchen::ManagedVMLifecycle::StateUnchanged, "capture pending" if File.exist?("receipt")
          end
        end
      DRIVER
    end

    assert kitchen("verify", "demo-local").last.success?
    original = state
    refute kitchen("publish", "demo-local").last.success?
    _, error, status = kitchen("destroy", "demo-local")
    refute status.success?
    assert_includes error, "capture pending"
    assert_equal original, state
    assert kitchen("publish", "demo-local").last.success?
    assert_equal original.fetch("last_action_id"), File.read(File.join(@root, "published"))
    assert kitchen("destroy", "demo-local").last.success?
  end

  it "rejects a retry when the verifier itself fails" do
    assert kitchen("verify", "demo-local").last.success?
    File.open(@driver, "a") do |file|
      file.write(<<~'VERIFIER')
        require "kitchen/verifier/dummy"
        class Kitchen::Verifier::Dummy
          def call(state)
            raise Kitchen::ActionFailed, "verifier failed"
          end
        end
      VERIFIER
    end
    refute kitchen("verify", "demo-local").last.success?
    refute kitchen("publish", "demo-local").last.success?
    refute File.exist?(File.join(@root, "published"))
  end

  %w{pre_verify post_verify finally_verify}.each do |hook|
    it "blocks publication after failed #{hook} until the same source passes again" do
      assert kitchen("verify", "demo-local").last.success?
      source = state.fetch("my_id")
      @config["lifecycle"] = { hook => %Q{"#{RbConfig.ruby}" -e "exit 1"} }
      refute kitchen("verify", "demo-local").last.success?
      refute kitchen("publish", "demo-local").last.success?
      refute File.exist?(File.join(@root, "published"))
      assert_equal source, state.fetch("my_id")

      @config.delete("lifecycle")
      assert kitchen("verify", "demo-local").last.success?
      assert kitchen("publish", "demo-local").last.success?
      assert_equal source, File.read(File.join(@root, "published"))
    end
  end
end
