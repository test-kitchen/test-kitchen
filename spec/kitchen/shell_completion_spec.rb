# SPDX-License-Identifier: Apache-2.0

require_relative "../spec_helper"
require "open3"
require "shellwords"
require "timeout"
require "tmpdir"

describe "Installed Kitchen shell completion" do
  let(:executable) { File.expand_path("../../bin/kitchen", __dir__) }
  let(:shell_env) do
    overrides = ENV.keys.grep(/\AKITCHEN_(?:(?:LOCAL|GLOBAL)_)?YA?ML\z/).to_h { |key| [key, nil] }
    overrides.merge(
      "KITCHEN_GLOBAL_YAML" => File.join(@project, "unused-global.yml"),
      "PATH" => [File.dirname(executable), File.dirname(Gem.ruby), ENV["PATH"]].join(File::PATH_SEPARATOR),
      "TERM" => "xterm",
      "ZDOTDIR" => @project
    )
  end

  before do
    @project = Dir.mktmpdir("kitchen-shell-completion")
    File.write(File.join(@project, "kitchen.yml"), <<~YAML)
      platforms: [{name: ubuntu-24.04}]
      suites: [{name: default}, {name: "space name"}]
    YAML
    FileUtils.touch(File.join(@project, "no-instance-file"))
    FileUtils.touch(File.join(@project, "option-file"))
  end

  after do
    FileUtils.remove_entry(@project)
  end

  def shell_binary(name)
    paths = ENV.fetch("PATH").split(File::PATH_SEPARATOR).map { |directory| File.join(directory, name) }
    paths.find do |path|
      next false unless File.file?(path) && File.executable?(path)
      next true unless name == "bash"

      Open3.capture2(path, "--version").first.match?(/version 5\./)
    end || unavailable("#{name == "bash" ? "Bash 5" : name} is unavailable")
  end

  def unavailable(reason)
    flunk reason if ENV["KITCHEN_REQUIRE_COMPLETION_SHELLS"] == "1"
    skip reason
  end

  def install(shell, filename)
    script, status = Open3.capture2e(shell_env, Gem.ruby, executable, "completion", shell, chdir: @project)
    assert status.success?, script
    File.write(File.join(@project, filename), script)
  end

  def read_prompt(reader, pattern)
    output = +""
    Timeout.timeout(10) do
      until (match = pattern.match(output))
        output << reader.readpartial(4096)
      end
      match
    end
  rescue Timeout::Error, EOFError, Errno::EIO => e
    flunk "Completion shell did not return its buffer (#{e.class}): #{output.inspect}"
  end

  def assert_interactive_completion(shell, flags, setup)
    require "pty"

    PTY.spawn(shell_env, shell, *flags, chdir: @project) do |reader, writer, pid|
      writer.sync = true
      writer.puts "#{setup}; PS1='__KITCHEN_READY__ '"
      read_prompt(reader, /(?:\r|\e\[J|\e\[\?2004h)__KITCHEN_READY__ /)
      {
        "kitchen verify --test-base-path=path def" => "default-ubuntu-2404",
        "kitchen verify 'space n" => "space name-ubuntu-2404",
        "kitchen test --destroy=never previous def" => "default-ubuntu-2404",
        "kitchen verify --test-base-path opt" => "option-file",
      }.each do |line, expected|
        buffer = complete_buffer(reader, writer, line)
        assert_equal expected, Shellwords.split(buffer).last, buffer
      end
      line = "kitchen verify no-instance"
      assert_equal line, complete_buffer(reader, writer, line)
    ensure
      begin
        Process.kill("KILL", pid)
        Process.wait(pid)
      rescue Errno::ESRCH, Errno::ECHILD
        # The shell exited on its own.
      end
    end
  rescue LoadError
    unavailable("PTY is unavailable")
  end

  def complete_buffer(reader, writer, line)
    writer.write("#{line}\t\e[99~")
    buffer = read_prompt(reader, /\r\n__KITCHEN_BUFFER__(.*?)__KITCHEN_END__\r\n/m)[1]
    writer.write("\x15")
    buffer
  end

  it "uses Bash 5 programmable completion and Readline quoting" do
    shell = shell_binary("bash")
    install("bash", "kitchen.bash")
    setup = <<~'BASH'.strip
      source ./kitchen.bash; set -o emacs; __kitchen_show() { printf '\n__KITCHEN_BUFFER__%s__KITCHEN_END__\n' "$READLINE_LINE"; }; bind -x '"\e[99~":__kitchen_show'
    BASH
    assert_interactive_completion(shell, %w{--noprofile --norc -i}, setup)
  end

  it "uses the Zsh completion system and its quoting" do
    shell = shell_binary("zsh")
    install("zsh", "_kitchen")
    setup = <<~'ZSH'.strip
      fpath=($PWD $fpath); autoload -Uz compinit; compinit -D; bindkey -e; __kitchen_show() { printf '\n__KITCHEN_BUFFER__%s__KITCHEN_END__\n' "$BUFFER"; zle redisplay; }; zle -N __kitchen_show; bindkey $'\e[99~' __kitchen_show
    ZSH
    assert_interactive_completion(shell, %w{-f -i}, setup)
  end

  it "uses Fish's completion engine to resolve context and candidates" do
    shell = shell_binary("fish")
    install("fish", "kitchen.fish")
    {
      "kitchen verify --test-base-path=path def" => "default-ubuntu-2404\n",
      "kitchen verify 'space n" => "space name-ubuntu-2404\n",
      "kitchen test --destroy=never previous def" => "default-ubuntu-2404\n",
      "kitchen verify --test-base-path opt" => "option-file\n",
      "kitchen verify no-instance" => "",
    }.each do |line, expected|
      code = 'set -g fish_complete_path $PWD $fish_complete_path; complete -C "$argv[1]"'
      stdout, stderr, status = Open3.capture3(shell_env, shell, "--no-config", "-c", code, line, chdir: @project)
      assert status.success?, stderr
      assert_empty stderr
      assert_equal expected, stdout
    end
  end
end
