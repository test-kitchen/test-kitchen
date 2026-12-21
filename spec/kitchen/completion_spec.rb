# SPDX-License-Identifier: Apache-2.0

require_relative "../spec_helper"
require "open3"
require "tmpdir"

require "kitchen/cli"
require "kitchen/completion"

describe "Kitchen shell completion" do
  let(:executable) { File.expand_path("../../bin/kitchen", __dir__) }
  let(:env) do
    {
      "KITCHEN_YAML" => nil,
      "KITCHEN_YML" => nil,
      "KITCHEN_LOCAL_YAML" => nil,
      "KITCHEN_LOCAL_YML" => nil,
      "KITCHEN_GLOBAL_YAML" => File.join(@project, "global.yml"),
    }
  end

  before do
    @project = Dir.mktmpdir("kitchen-completion")
  end

  after do
    FileUtils.remove_entry(@project)
  end

  def kitchen(*args)
    stdout, stderr, status = Open3.capture3(env, Gem.ruby, *cli_coverage_arguments, executable, *args, chdir: @project)
    assert status.success?, stderr
    assert_empty stderr
    stdout
  end

  def candidates(command = "verify", prefix = "", *preceding)
    header, *names = kitchen("__complete", "zsh", command, prefix, *preceding).split("\0")
    assert_equal "instances", header
    names
  end

  def write_config(file = "kitchen.yml", content)
    File.write(File.join(@project, file), content)
  end

  it "keeps the fast-path command list aligned with the CLI's selector commands" do
    selector_commands = Kitchen::CLI.tasks.values.select { |command| command.usage.include?("INSTANCE|REGEXP") }
    assert_equal selector_commands.map { |command| command.usage.split.first }.sort, Kitchen::Completion::INSTANCE_COMMANDS.sort
    assert_equal :list, Kitchen::CLI.map[:status]
    assert_empty Kitchen::CLI.class_options
  end

  it "matches the list command's files, precedence, filters, and name normalisation" do
    env["KITCHEN_YML"] = "project.yml"
    env["KITCHEN_LOCAL_YML"] = "override.yml"
    write_config("global.yml", <<~YAML)
      driver: dummy
      provisioner: dummy
      transport: dummy
      verifier:
        name: busser
      platforms:
        - name: ignored
    YAML
    write_config("project.yml", <<~YAML)
      platforms:
        - name: ubuntu-24.04
        - name: windows-2025
      suites:
        - name: default
    YAML
    write_config("override.yml", <<~YAML)
      suites:
        - name: default_extra
          includes: [/^ubuntu/]
          excludes: [ubuntu-24.04]
        - name: other
          excludes: [ubuntu-24.04]
    YAML

    names = candidates
    assert_equal %w{default-extra-ubuntu-2404 other-windows-2025}, names
    %w{verify build publish}.each do |command|
      assert_equal %w{default-extra-ubuntu-2404}, candidates(command, "def")
    end
    refute File.exist?(File.join(@project, ".kitchen"))
    assert_equal names, kitchen("list", "--bare").lines.map(&:chomp).sort

    write_config("override.yml", "suites: [{name: changed}]")
    assert_equal %w{changed-ubuntu-2404 changed-windows-2025}, candidates
  end

  it "offers literal names without loading configured plugins or creating state" do
    write_config <<~YAML
      driver: completion-plugin-that-does-not-exist
      platforms: [{name: ubuntu}]
      suites: [{name: "weird[ *"}]
    YAML

    assert_equal ["weird[ *-ubuntu"], candidates("verify", "weird[")
    assert_empty candidates("verify", "Weird")
    refute File.exist?(File.join(@project, ".kitchen"))
  end

  it "returns no candidates for missing, malformed, or ERB configuration" do
    assert_empty candidates
    write_config "platforms: ["
    assert_empty candidates
    write_config "platforms: *missing"
    assert_empty candidates
    write_config <<~YAML
      platforms: [{name: ubuntu}]
      suites: [{name: default, includes: ["/[broken/"]}]
    YAML
    assert_empty candidates
    write_config "platforms: [{name: ubuntu}]\nsuites: [{name: default}]"
    write_config "kitchen.local.yml", '<% File.write("erb-ran", "yes") %>'
    assert_empty candidates
    refute File.exist?(File.join(@project, "erb-ran"))
  end

  it "recognises selectors after options and in later test positions" do
    write_config "platforms: [{name: ubuntu}]\nsuites: [{name: default}]"

    assert_equal %w{default-ubuntu}, candidates("test", "def", "--destroy=never", "previous")
    assert_equal %w{default-ubuntu}, candidates("verify", "def", "-t", "a path")
    assert_equal %w{default-ubuntu}, candidates("verify", "def", "-c2", "-pf")
    assert_equal %w{default-ubuntu}, candidates("verify", "def", "--run-id-file=run.json")
    assert_equal %w{default-ubuntu}, candidates("logs", "def", "--run-id", "run-123")
    assert_equal %w{default-ubuntu}, candidates("exec", "def", "-c", "echo hi")
    assert_equal %w{default-ubuntu}, candidates("status", "def")
    assert_equal %w{default-ubuntu}, candidates("snapshot", "def", "export", "-l", "info")
    assert_empty kitchen("__complete", "zsh", "verify", "def", "-t")
    assert_empty kitchen("__complete", "zsh", "verify", "def", "--unknown")
    assert_empty kitchen("__complete", "zsh", "verify", "def", "previous")
    assert_empty kitchen("__complete", "zsh", "snapshot", "def", "export", "previous")
    assert_empty kitchen("__complete", "zsh", "box", "def")
    assert_equal ["instances", "default-ubuntu"],
      kitchen("__complete", "bash", "kitchen verify --test-base-path='a path' \"def", "\"def").split("\0")
  end

  it "completes publish selectors and the nested status command in Bash, Zsh and Fish" do
    write_config "platforms: [{name: ubuntu}]\nsuites: [{name: default}]"

    assert_equal %w{default-ubuntu status}, candidates("publish")
    assert_equal %w{status}, candidates("publish", "sta")
    assert_equal %w{default-ubuntu}, candidates("publish", "def", "status", "--artifact-id", "ami-example")
    assert_equal %w{default-ubuntu}, candidates("publish", "def", "status", "--json")
    assert_empty kitchen("__complete", "zsh", "publish", "def", "status", "--artifact-id")
    assert_empty kitchen("__complete", "zsh", "publish", "def", "status", "previous")
    assert_equal %w{instances status}, kitchen("__complete", "bash", "kitchen publish sta", "sta").split("\0")
    assert_equal %w{instances default-ubuntu},
      kitchen("__complete", "bash", "kitchen publish status --artifact-id=ami-example def", "def").split("\0")
    assert_equal %w{instances default-ubuntu},
      kitchen("__complete", "fish", "publish", "def", "status", "--artifact-id=ami-example").split("\0")
  end

  it "parses options without loading the full CLI at completion time" do
    write_config "platforms: [{name: ubuntu}]\nsuites: [{name: default}]"
    lib = File.expand_path("../../lib", __dir__)
    code = <<~RUBY
      require "kitchen/completion"
      Kitchen::Completion.query(ARGV, $stdout)
      abort "Completion loaded the full CLI" if defined?(Kitchen::CLI) || defined?(Kitchen::Instance)
    RUBY
    stdout, stderr, status = Open3.capture3(env, Gem.ruby, "-I", lib, "-e", code, "fish", "verify", "def",
      "--test-base-path=path", chdir: @project)
    assert status.success?, stderr
    assert_equal "instances\0default-ubuntu\0", stdout
  end

  it "handles the shell query protocol when input is missing" do
    write_config "platforms: [{name: ubuntu}]\nsuites: [{name: default}]"

    assert_equal ["instances", "default-ubuntu"], kitchen("__complete", "fish", "verify", "def").split("\0")
    assert_empty kitchen("__complete", "fish", "verify", "--")
    assert_empty kitchen("__complete", "bash", "kitchen verify")
    assert_empty kitchen("__complete", "unknown", "verify", "def")
  end

  it "prints installable shell definitions without loading project configuration" do
    write_config "this is not valid Kitchen configuration"
    write_config ".kitchen.yml", "both configuration paths are present"

    assert_includes kitchen("completion", "bash"), "complete -o default"
    assert_includes kitchen("completion", "zsh"), "#compdef kitchen"
    assert_includes kitchen("completion", "fish"), "complete -c kitchen"
    refute File.exist?(File.join(@project, ".kitchen"))
  end
end
