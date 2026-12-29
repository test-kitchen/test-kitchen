#
# Author:: Fletcher Nichol (<fnichol@nichol.ca>)
#
# Copyright (C) 2014, Fletcher Nichol
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#    https://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

require_relative "../spec_helper"

require "json"
require "kitchen"

describe Kitchen::Logger do
  before do
    @orig_stdout = $stdout
    $stdout = StringIO.new
  end

  after do
    $stdout = @orig_stdout
  end

  def colorize(*args)
    Kitchen::Color.colorize(*args)
  end

  def log_tmpname
    t = Time.now.strftime("%Y%m%d")
    "kitchen-#{t}-#{$$}-#{rand(0x100000000).to_s(36)}.log"
  end

  def structured_events(io)
    io.string.lines.map { |line| JSON.parse(line) }
  end

  let(:opts) do
    { color: :red, colorize: true }
  end

  let(:logger) do
    Kitchen::Logger.new(opts)
  end

  it "sets the log level to :info by default" do
    _(logger.level).must_equal Kitchen::Util.to_logger_level(:info)
    _(logger.debug?).must_equal false
    _(logger.info?).must_equal true
    _(logger.error?).must_equal true
    _(logger.warn?).must_equal true
    _(logger.fatal?).must_equal true
  end

  it "sets a level at creation" do
    opts[:level] = Kitchen::Util.to_logger_level(:warn)

    _(logger.level).must_equal Kitchen::Util.to_logger_level(:warn)
    _(logger.info?).must_equal false
    _(logger.warn?).must_equal true
    _(logger.fatal?).must_equal true
  end

  it "sets a level after creation" do
    logger.level = Kitchen::Util.to_logger_level(:fatal)

    _(logger.level).must_equal Kitchen::Util.to_logger_level(:fatal)
    _(logger.warn?).must_equal false
    _(logger.fatal?).must_equal true
  end

  it "datetime_format is nil by default" do
    _(logger.datetime_format).must_be_nil
  end

  it "sets datetime_format after creation" do
    logger.datetime_format = "smart?"

    _(logger.datetime_format).must_equal "smart?"
  end

  it "sets progname to Kitchen by default" do
    _(logger.progname).must_equal "Kitchen"
  end

  it "sets progname at creation" do
    opts[:progname] = "Dream Theater"

    _(logger.progname).must_equal "Dream Theater"
  end

  it "sets progname after creation" do
    logger.progname = "MASTA"

    _(logger.progname).must_equal "MASTA"
  end

  describe "diagnostic redaction" do
    let(:console) { StringIO.new }
    let(:text_log) { StringIO.new }
    let(:json_log) { StringIO.new }
    let(:logger) do
      Kitchen::Logger.new(stdout: console, logdev: text_log, structured_logdev: json_log)
    end

    before { Kitchen::Redaction.reset }
    after { Kitchen::Redaction.reset }

    it "redacts complete credentials on the console and direct log devices" do
      message = <<~MESSAGE.chomp
        connecting DB_PASSWORD="a quoted \\"password\\" bearer inside-quoted-password" https://user:url%21secret@example.test/path
        bearer token.with_+/=padding API_TOKEN=key.i!d/+== ready
        PRIVATE_KEY=-----BEGIN OPENSSH PRIVATE KEY-----
        example-private-material
        -----END OPENSSH PRIVATE KEY-----
        connection refused
      MESSAGE
      excerpts = ["a quoted", "inside-quoted-password", "url%21secret", "token.with_", "key.i!d", "example-private-material"]
      expected = <<~MESSAGE.chomp
        connecting DB_PASSWORD="******" https://user:******@example.test/path
        bearer ****** API_TOKEN=****** ready
        PRIVATE_KEY=******
        connection refused
      MESSAGE

      logger.error(message)
      logger.logdev.error(message)
      logger.structured_logdev.error(message)

      [console, text_log, json_log].each do |sink|
        excerpts.each { |secret| _(sink.string).wont_include secret }
      end
      _(console.string).must_include ">>>>>> #{expected}"
      _(text_log.string.scan(expected).size).must_equal 2
      structured_events(json_log).each do |event|
        _(event.fetch("message")).must_equal expected
        _(event.fetch("level")).must_equal "error"
      end
    end

    it "filters structured arguments and blocks before formatting console messages" do
      logger.info({ authorization: "fake-argument-credential", target: "example.test" })
      logger.warn { { authorization: "fake-block-credential", target: "example.test" } }
      logger.logdev.banner { { authorization: "fake-banner-credential", target: "example.test" } }
      logger.info([{ authorization: "fake-array-credential" }])

      _(console.string).must_include "example.test"
      _(text_log.string).must_include "-----> "
      [console, text_log, json_log].each do |sink|
        _(sink.string).must_include "******"
        _(sink.string).wont_match(/fake-(?:argument|block|banner|array)-credential/)
      end
      _(structured_events(json_log).map { |event| event.fetch("level") }).must_equal %w{info warn info}
    end

    it "filters registered mapping keys without overwriting safe entries" do
      Kitchen.register_secret("fake-dynamic-key")
      Kitchen.register_secret("another-dynamic-key")
      logger.with_metadata(action: "converge", "fake-dynamic-key" => "diagnostic context") do
        logger.error(
          "fake-dynamic-key" => "first entry", "another-dynamic-key" => "second entry",
          "******" => "existing entry"
        )
      end

      [console, text_log, json_log].each do |sink|
        _(sink.string).wont_match(/(?:fake|another)-dynamic-key/)
        _(sink.string).must_include "first entry"
        _(sink.string).must_include "second entry"
        _(sink.string).must_include "existing entry"
      end
      event = structured_events(json_log).first
      _(event.fetch("action")).must_equal "converge"
      _(event.fetch("******")).must_equal "diagnostic context"
    end

    it "registers rotations for later messages and joins writes within the existing line" do
      logger.level = ::Logger::DEBUG
      logger.info("old credential long-panel remains in the earlier record")
      Kitchen.register_secret("long-panel")
      Kitchen.register_secret("panel-x")
      Kitchen.register_secret("Q")
      logger << "D      before long-pa"
      logger << "nel-x Q/q after\n"

      events = structured_events(json_log)
      _(events.first.fetch("message")).must_include "long-panel"
      _(events.last.values_at("level", "event_type", "message")).must_equal(
        ["debug", "stream", "before ****** ******/q after"]
      )
      _(console.string).must_include "D      before ****** ******/q after\n"
      _(text_log.string).must_include "D      before ****** ******/q after"
      Kitchen::Redaction.reset
      logger.info("later run long-panel")
      _(structured_events(json_log).last.fetch("message")).must_equal "later run long-panel"
    end

    it "keeps non-ASCII command output that is tagged as binary" do
      Kitchen.register_secret("geheim-ü".b)
      logger << "✘ Paket für nginx fehlt, password=hidden-credential geheim-ü\n".b
      logger.error("Fehler: Paket für nginx fehlt".b)

      _(structured_events(json_log).map { |event| event.fetch("message") }).must_equal(
        ["✘ Paket für nginx fehlt, password=****** ******", "Fehler: Paket für nginx fehlt"]
      )
    end

    it "omits a message the policy cannot check while keeping framing and metadata" do
      logger.with_metadata(instance: "default-test", action: "converge") do
        logger.warn("password=hidden-credential \xFF")
      end

      _(console.string).must_equal "$$$$$$ #{Kitchen::Redaction::OMITTED}\n"
      _(text_log.string).must_include Kitchen::Redaction::OMITTED
      _(structured_events(json_log).first.values_at("level", "instance", "action", "message")).must_equal(
        ["warn", "default-test", "converge", Kitchen::Redaction::OMITTED]
      )
    end
  end

  describe "stdout-based logger" do
    let(:stdout) { StringIO.new }

    before { opts[:stdout] = stdout }

    it "sets up a simple STDOUT logger by default" do
      opts.delete(:stdout)
      logger.info("hello")

      _($stdout.string).must_equal colorize("       hello", opts[:color]) + "\n"
    end

    it "sets up a simple STDOUT logger by default with no color" do
      opts[:colorize] = false
      opts.delete(:stdout)
      logger.info("hello")

      _($stdout.string).must_equal "       hello\n"
    end

    it "accepts a :stdout option to redirect output" do
      logger.info("hello")

      _(stdout.string).must_equal colorize("       hello", opts[:color]) + "\n"
    end

    it "accepts a :stdout option to redirect output with no color" do
      opts[:colorize] = false
      logger.info("hello")

      _(stdout.string).must_equal "       hello\n"
    end

    it "emits no escape sequences when the color does not resolve" do
      opts[:color] = :not_a_real_color
      logger.info("hello")

      _(stdout.string).must_equal "       hello\n"
    end

    it "emits no escape sequences when the color is nil" do
      opts[:color] = nil
      logger.info("hello")

      _(stdout.string).must_equal "       hello\n"
    end

    it "wraps each line in the color and a reset" do
      opts[:color] = :cyan
      logger.info("hello")

      _(stdout.string).must_equal "\e[36m       hello\e[0m\n"
    end

    it "passes binary stream bytes through unaltered" do
      opts[:color] = :cyan
      logger << "caf\xC3\xA9 \xFF\n".dup.force_encoding(Encoding::ASCII_8BIT)

      # \e[36m + seven-space info prefix + the original bytes + \e[0m + newline
      _(stdout.string.bytes).must_equal(
        [27, 91, 51, 54, 109] + ([32] * 7) +
        [99, 97, 102, 195, 169, 32, 255] + [27, 91, 48, 109, 10]
      )
    end

    describe "for severity" do
      before { opts[:level] = Kitchen::Util.to_logger_level(:debug) }

      it "logs to banner" do
        logger.banner("yo")

        _(stdout.string).must_equal colorize("-----> yo", opts[:color]) + "\n"
      end

      it "logs to banner with no color" do
        opts[:colorize] = false
        logger.banner("yo")

        _(stdout.string).must_equal "-----> yo\n"
      end

      it "logs to debug" do
        logger.debug("yo")

        _(stdout.string).must_equal colorize("D      yo", opts[:color]) + "\n"
      end

      it "logs to debug with no color" do
        opts[:colorize] = false
        logger.debug("yo")

        _(stdout.string).must_equal "D      yo\n"
      end

      it "logs to info" do
        logger.info("yo")

        _(stdout.string).must_equal colorize("       yo", opts[:color]) + "\n"
      end

      it "logs to info with no color" do
        opts[:colorize] = false
        logger.info("yo")

        _(stdout.string).must_equal "       yo\n"
      end

      it "logs to info from a block" do
        logger.info { "yo" }

        _(stdout.string).must_equal colorize("       yo", opts[:color]) + "\n"
      end

      it "does not evaluate skipped severity blocks" do
        opts[:level] = Kitchen::Util.to_logger_level(:warn)
        called = false

        logger.info { called = true }

        _(called).must_equal false
        _(stdout.string).must_equal ""
      end

      it "logs to error" do
        logger.error("yo")

        _(stdout.string).must_equal colorize(">>>>>> yo", opts[:color]) + "\n"
      end

      it "logs to error with no color" do
        opts[:colorize] = false
        logger.error("yo")

        _(stdout.string).must_equal ">>>>>> yo\n"
      end

      it "logs to warn" do
        logger.warn("yo")

        _(stdout.string).must_equal colorize("$$$$$$ yo", opts[:color]) + "\n"
      end

      it "logs to warn with no color" do
        opts[:colorize] = false
        logger.warn("yo")

        _(stdout.string).must_equal "$$$$$$ yo\n"
      end

      it "logs to fatal" do
        logger.fatal("yo")

        _(stdout.string).must_equal colorize("!!!!!! yo", opts[:color]) + "\n"
      end

      it "logs to fatal with no color" do
        opts[:colorize] = false
        logger.fatal("yo")

        _(stdout.string).must_equal "!!!!!! yo\n"
      end

      it "logs to unknown" do
        logger.unknown("yo")

        _(stdout.string).must_equal colorize("?????? yo", opts[:color]) + "\n"
      end

      it "logs to unknown with no color" do
        opts[:colorize] = false
        logger.unknown("yo")

        _(stdout.string).must_equal "?????? yo\n"
      end
    end

    describe "#<<" do
      it "message with a newline are logged on info" do
        logger << "yo\n"

        _(stdout.string).must_equal colorize("       yo", opts[:color]) + "\n"
      end

      it "message with multiple newlines are separately logged on info" do
        logger << "yo\nheya\n"

        _(stdout.string).must_equal(
          colorize("       yo", opts[:color]) + "\n" +
          colorize("       heya", opts[:color]) + "\n"
        )
      end

      it "message with info, error, and banner lines will be preserved" do
        logger << [
          "-----> banner",
          "       info",
          ">>>>>> error",
          "vanilla",
        ].join("\n").concat("\n")

        _(stdout.string).must_equal(
          colorize("-----> banner", opts[:color]) + "\n" +
          colorize("       info", opts[:color]) + "\n" +
          colorize(">>>>>> error", opts[:color]) + "\n" +
          colorize("       vanilla", opts[:color]) + "\n"
        )
      end

      it "message with line that is not newline terminated will be buffered" do
        logger << [
          "-----> banner",
          "       info",
          "partial",
        ].join("\n")

        _(stdout.string).must_equal(
          colorize("-----> banner", opts[:color]) + "\n" +
          colorize("       info", opts[:color]) + "\n"
        )
      end

      it "logger with buffered data will flush on next message with newline" do
        logger << "partial"
        logger << "ly\nokay\n"

        _(stdout.string).must_equal(
          colorize("       partially", opts[:color]) + "\n" +
          colorize("       okay", opts[:color]) + "\n"
        )
      end

      it "logger that receives mixed first chunk will flush next message with newline" do
        logger << "partially\no"
        logger << "kay\n"

        _(stdout.string).must_equal(
          colorize("       partially", opts[:color]) + "\n" +
          colorize("       okay", opts[:color]) + "\n"
        )
      end

      it "logger chomps carriage return characters" do
        logger << [
          "-----> banner\r",
          "vanilla\r",
        ].join("\n").concat("\n")

        _(stdout.string).must_equal(
          colorize("-----> banner", opts[:color]) + "\n" +
          colorize("       vanilla", opts[:color]) + "\n"
        )
      end

      it "preserves debug, warning, and fatal looking stream lines as info text" do
        logger << [
          "D      debug",
          "$$$$$$ warning",
          "!!!!!! fatal",
        ].join("\n").concat("\n")

        _(stdout.string).must_equal(
          colorize("       D      debug", opts[:color]) + "\n" +
          colorize("       $$$$$$ warning", opts[:color]) + "\n" +
          colorize("       !!!!!! fatal", opts[:color]) + "\n"
        )
      end

      it "recognizes a prefix that is split across chunk boundaries" do
        logger << "---"
        logger << "--> banner\n"

        _(stdout.string).must_equal(
          colorize("-----> banner", opts[:color]) + "\n"
        )
      end

      it "handles a bare prefix carrying no message" do
        logger << [
          "-----> ",
          "       ",
          ">>>>>> ",
        ].join("\n").concat("\n")

        _(stdout.string).must_equal(
          colorize("-----> ", opts[:color]) + "\n" +
          colorize("       ", opts[:color]) + "\n" +
          colorize(">>>>>> ", opts[:color]) + "\n"
        )
      end

      it "treats a too-short near-miss prefix as unprefixed output" do
        logger << [
          ">>>>> five",
          "----->six",
          "   ",
        ].join("\n").concat("\n")

        _(stdout.string).must_equal(
          colorize("       >>>>> five", opts[:color]) + "\n" +
          colorize("       ----->six", opts[:color]) + "\n" +
          colorize("          ", opts[:color]) + "\n"
        )
      end

      it "ignores an empty chunk" do
        logger << ""

        _(stdout.string).must_equal ""
      end

      it "emits every line of a chunk carrying many lines" do
        logger << Array.new(500) { |i| "       line #{i}" }.join("\n").concat("\n")

        _(stdout.string.lines.size).must_equal 500
        _(stdout.string.lines.first).must_equal(
          colorize("       line 0", opts[:color]) + "\n"
        )
        _(stdout.string.lines.last).must_equal(
          colorize("       line 499", opts[:color]) + "\n"
        )
      end

      it "keeps an unterminated tail buffered across many chunks" do
        250.times { |i| logger << "       line #{i}\n" }
        logger << "       trailing with no newline"

        _(stdout.string.lines.size).must_equal 250
      end
    end
  end

  describe "opened IO logdev-based logger" do
    let(:logdev) { StringIO.new }

    before { opts[:logdev] = logdev }

    describe "for severity" do
      before { opts[:level] = Kitchen::Util.to_logger_level(:debug) }

      let(:ts) { '\\[[^\\]]+\\]' }

      it "logs to banner" do
        logger.banner("yo")

        _(logdev.string).must_match(/^I, #{ts}  INFO -- Kitchen: -----> yo$/)
      end

      it "logs to debug" do
        logger.debug("yo")

        _(logdev.string).must_match(/^D, #{ts} DEBUG -- Kitchen: yo$/)
      end

      it "logs to info" do
        logger.info("yo")

        _(logdev.string).must_match(/^I, #{ts}  INFO -- Kitchen: yo$/)
      end

      it "logs to info from a block" do
        logger.info { "yo" }

        _(logdev.string).must_match(/^I, #{ts}  INFO -- Kitchen: yo$/)
      end

      it "logs to error" do
        logger.error("yo")

        _(logdev.string).must_match(/^E, #{ts} ERROR -- Kitchen: yo$/)
      end

      it "logs to warn" do
        logger.warn("yo")

        _(logdev.string).must_match(/^W, #{ts}  WARN -- Kitchen: yo$/)
      end

      it "logs to fatal" do
        logger.fatal("yo")

        _(logdev.string).must_match(/^F, #{ts} FATAL -- Kitchen: yo$/)
      end

      it "logs to unknown" do
        logger.unknown("yo")

        _(logdev.string).must_match(/^A, #{ts}   ANY -- Kitchen: yo$/)
      end
    end
  end

  describe "opened IO structured logdev-based logger" do
    let(:structured_logdev) { StringIO.new }

    before do
      opts[:structured_logdev] = structured_logdev
      opts[:metadata] = {
        kitchen_run_id: "run-123",
        instance: "default-ubuntu-2404",
        suite: "default",
        platform: "ubuntu-24.04",
      }
      opts[:level] = Kitchen::Util.to_logger_level(:debug)
    end

    it "writes one JSON object per log event with severity and metadata" do
      logger.warn("careful")

      event = structured_events(structured_logdev).fetch(0)
      _(event["level"]).must_equal "warn"
      _(event["event_type"]).must_equal "log"
      _(event["message"]).must_equal "careful"
      _(event["progname"]).must_equal "Kitchen"
      _(event["kitchen_run_id"]).must_equal "run-123"
      _(event["instance"]).must_equal "default-ubuntu-2404"
      _(event["sequence"]).must_equal 1
      _(event["timestamp"]).wont_be_nil
      _(Time.iso8601(event["timestamp"])).must_be_kind_of Time
    end

    it "writes banner events without relying on text log prefixes" do
      logger.banner("Creating <default-ubuntu-2404>...")

      event = structured_events(structured_logdev).fetch(0)
      _(event["level"]).must_equal "info"
      _(event["event_type"]).must_equal "banner"
      _(event["message"]).must_equal "Creating <default-ubuntu-2404>..."
    end

    it "maps streamed Kitchen-prefixed lines to structured levels" do
      logger << [
        "-----> banner",
        "$$$$$$ warning",
        ">>>>>> error",
        "       info",
        "plain",
      ].join("\n").concat("\n")

      events = structured_events(structured_logdev)
      _(events.map { |event| event["level"] })
        .must_equal %w{info warn error info info}
      _(events.map { |event| event["message"] })
        .must_equal %w{banner warning error info plain}
      _(events.map { |event| event["event_type"] })
        .must_equal %w{banner stream stream stream stream}
    end

    it "layers nested metadata scopes with the innermost winning" do
      logger.with_metadata(action: "create", depth: "outer") do
        logger.with_metadata(depth: "inner") do
          logger.info("nested")
        end
        logger.info("outer only")
      end

      nested, outer = structured_events(structured_logdev)
      _(nested["action"]).must_equal "create"
      _(nested["depth"]).must_equal "inner"
      _(outer["depth"]).must_equal "outer"
    end

    it "does not let a metadata scope mutate the base metadata" do
      logger.with_metadata(instance: "overridden") do
        logger.info("inside")
      end
      logger.info("after")

      inside, after = structured_events(structured_logdev)
      _(inside["instance"]).must_equal "overridden"
      _(after["instance"]).must_equal "default-ubuntu-2404"
    end

    it "applies temporary metadata to structured events" do
      logger.with_metadata(instance_session_id: "session-123", action: "create") do
        logger.info("inside action")
      end
      logger.info("outside action")

      inside, outside = structured_events(structured_logdev)
      _(inside["instance_session_id"]).must_equal "session-123"
      _(inside["action"]).must_equal "create"
      _(outside.key?("instance_session_id")).must_equal false
      _(outside.key?("action")).must_equal false
    end
  end

  describe "the time stdlib" do
    # Timestamp formatting relies on Time#iso8601, which the "time" stdlib adds
    # to core Time. On Ruby 3.4+ the instance method is part of core, and other
    # specs in this suite load "time" transitively, so a missing require is only
    # visible in a clean process on the oldest supported Ruby. See #2082.
    it "is required by every file that formats a timestamp" do
      script = <<-RUBY
        require "kitchen"
        require "kitchen/driver/dummy"
        Time.now.utc.iso8601(6)
        Time.iso8601("2026-01-01T00:00:00Z")
      RUBY
      lib = File.expand_path("../../lib", __dir__)
      output = IO.popen([Gem.ruby, "-I#{lib}", "-e", script], err: %i{child out}, &:read)

      _($?.success?).must_equal true,
        "requiring kitchen in a clean Ruby process failed:\n#{output}"
    end
  end

  describe "combined stdout and logdev logger" do
    let(:stdout) { StringIO.new }
    let(:logdev) { StringIO.new }

    before do
      opts[:stdout] = stdout
      opts[:logdev] = logdev
      opts[:level] = Kitchen::Util.to_logger_level(:debug)
    end

    it "fans out block logging while evaluating the block once" do
      calls = 0

      logger.info do
        calls += 1
        "yo"
      end

      _(calls).must_equal 1
      _(stdout.string).must_equal colorize("       yo", opts[:color]) + "\n"
      _(logdev.string).must_match(/INFO -- Kitchen: yo$/)
    end
  end

  describe "file IO logdev-based logger" do
    let(:logfile) { File.join Dir.tmpdir, log_tmpname }

    before do
      opts[:logdev] = logfile
      FakeFS.activate!
      FileUtils.mkdir_p("/tmp")
    end

    after do
      FakeFS.deactivate!
      FakeFS::FileSystem.clear
    end

    describe "for severity" do
      before { opts[:level] = Kitchen::Util.to_logger_level(:debug) }

      let(:ts) { '\\[[^\\]]+\\]' }

      it "logs to banner" do
        logger.banner("yo")

        _(File.read(logfile)).must_match(/^I, #{ts}  INFO -- Kitchen: -----> yo$/)
      end

      it "logs to debug" do
        logger.debug("yo")

        _(File.read(logfile)).must_match(/^D, #{ts} DEBUG -- Kitchen: yo$/)
      end

      it "logs to info" do
        logger.info("yo")

        _(File.read(logfile)).must_match(/^I, #{ts}  INFO -- Kitchen: yo$/)
      end

      it "logs to error" do
        logger.error("yo")

        _(File.read(logfile)).must_match(/^E, #{ts} ERROR -- Kitchen: yo$/)
      end

      it "logs to warn" do
        logger.warn("yo")

        _(File.read(logfile)).must_match(/^W, #{ts}  WARN -- Kitchen: yo$/)
      end

      it "logs to fatal" do
        logger.fatal("yo")

        _(File.read(logfile)).must_match(/^F, #{ts} FATAL -- Kitchen: yo$/)
      end

      it "logs to unknown" do
        logger.unknown("yo")

        _(File.read(logfile)).must_match(/^A, #{ts}   ANY -- Kitchen: yo$/)
      end
    end
  end
end
