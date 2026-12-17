#
# Author:: Fletcher Nichol (<fnichol@nichol.ca>)
#
# Copyright (C) 2012, Fletcher Nichol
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
require "stringio"
require "json"

require "kitchen/logging"
require "kitchen/instance"
require "kitchen/driver"
require "kitchen/driver/dummy"
require "kitchen/platform"
require "kitchen/provisioner"
require "kitchen/provisioner/dummy"
require "kitchen/suite"
require "kitchen/transport/dummy"
require "kitchen/verifier/dummy"

class DummyStateFile
  def initialize(*)
    @_state = {}
  end

  def with_publication_lock
    yield
  end

  def read
    @_state.dup
  end

  def write(state)
    @_state = state.dup
  end

  def destroy
    @_state = {}
  end

  def diagnose
    {}
  end
end

class SerialDummyDriver < Kitchen::Driver::Dummy
  no_parallel_for :create, :destroy

  attr_reader :action_in_mutex

  def initialize(config = {})
    super(config)
    @action_in_mutex = {}
  end

  def track_locked(action)
    @action_in_mutex ||= {}
    @action_in_mutex[action] = Kitchen::Instance.mutexes[self.class].locked?
  end

  def create(state)
    track_locked(:create)
    super
  end

  def destroy(state)
    track_locked(:destroy)
    super
  end
end

class SerialDummyVerifier < Kitchen::Verifier::Dummy
  no_parallel_for :verify

  attr_reader :action_in_mutex

  def initialize(config = {})
    super(config)
    @action_in_mutex = {}
  end

  def track_locked(action)
    @action_in_mutex ||= {}
    @action_in_mutex[action] = Kitchen::Instance.mutexes[self.class].locked?
  end

  def call(state)
    track_locked(:verify)
    super
  end
end

describe Kitchen::Instance do
  let(:driver)          { Kitchen::Driver::Dummy.new({}) }
  let(:logger_io)       { StringIO.new }
  let(:structured_io)   { StringIO.new }
  let(:logger)          { Kitchen::Logger.new(logdev: logger_io, structured_logdev: structured_io) }
  let(:instance)        { Kitchen::Instance.new(opts) }
  let(:lifecycle_hooks) { Kitchen::LifecycleHooks.new({}, state_file) }
  let(:provisioner)     { Kitchen::Provisioner::Dummy.new({}) }
  let(:state_file)      { DummyStateFile.new }
  let(:transport)       { Kitchen::Transport::Dummy.new({}) }
  let(:verifier)        { Kitchen::Verifier::Dummy.new({}) }

  let(:opts) do
    { suite: suite, platform: platform, driver: driver, lifecycle_hooks: lifecycle_hooks,
      provisioner: provisioner, verifier: verifier,
      logger: logger, state_file: state_file, transport: transport }
  end

  def suite(name = "suite")
    @suite ||= Kitchen::Suite.new(name: name)
  end

  def platform(name = "platform")
    @platform ||= Kitchen::Platform.new(name: name)
  end

  describe ".name_for" do
    it "combines the suite and platform names with a dash" do
      _(Kitchen::Instance.name_for(suite("suite"), platform("platform")))
        .must_equal "suite-platform"
    end

    it "squashes periods in suite name" do
      _(Kitchen::Instance.name_for(suite("suite.ness"), platform("platform")))
        .must_equal "suiteness-platform"
    end

    it "squashes periods in platform name" do
      _(Kitchen::Instance.name_for(suite("suite"), platform("platform.s")))
        .must_equal "suite-platforms"
    end

    it "squashes periods in suite and platform names" do
      _(Kitchen::Instance.name_for(suite("s.s"), platform("p.p")))
        .must_equal "ss-pp"
    end

    it "transforms underscores to dashes in suite name" do
      _(Kitchen::Instance.name_for(suite("suite_ness"), platform("platform")))
        .must_equal "suite-ness-platform"
    end

    it "transforms underscores to dashes in platform name" do
      _(Kitchen::Instance.name_for(suite("suite"), platform("platform_s")))
        .must_equal "suite-platform-s"
    end

    it "transforms underscores to dashes in suite and platform names" do
      _(Kitchen::Instance.name_for(suite("_s__s_"), platform("pp_")))
        .must_equal "-s--s--pp-"
    end

    it "transforms forward slashes to dashes in suite name" do
      _(Kitchen::Instance.name_for(suite("suite/ness"), platform("platform")))
        .must_equal "suite-ness-platform"
    end

    it "transforms forward slashes to dashes in platform name" do
      _(Kitchen::Instance.name_for(suite("suite"), platform("platform/s")))
        .must_equal "suite-platform-s"
    end

    it "transforms forward slashes to dashes in suite and platform names" do
      _(Kitchen::Instance.name_for(suite("/s//s/"), platform("pp/")))
        .must_equal "-s--s--pp-"
    end
  end

  describe "#suite" do
    it "returns its suite" do
      _(instance.suite).must_equal suite
    end

    it "raises an ArgumentError if missing" do
      opts.delete(:suite)
      _ { Kitchen::Instance.new(opts) }.must_raise Kitchen::ClientError
    end
  end

  describe "#platform" do
    it "returns its platform" do
      _(instance.platform).must_equal platform
    end

    it "raises an ArgumentError if missing" do
      opts.delete(:platform)
      _ { Kitchen::Instance.new(opts) }.must_raise Kitchen::ClientError
    end
  end

  describe "#driver" do
    it "returns its driver" do
      _(instance.driver).must_equal driver
    end

    it "raises an ArgumentError if missing" do
      opts.delete(:driver)
      _ { Kitchen::Instance.new(opts) }.must_raise Kitchen::ClientError
    end

    it "sets Driver#instance to itself" do
      # it's mind-bottling
      _(instance.driver.instance).must_equal instance
    end
  end

  describe "#logger" do
    it "returns its logger" do
      _(instance.logger).must_equal logger
    end

    it "uses Kitchen.logger by default" do
      opts.delete(:logger)
      _(instance.logger).must_equal Kitchen.logger
    end
  end

  describe "action session metadata" do
    before do
      Kitchen.stubs(:run_id).returns("run-123")
      Kitchen::Instance::ActionRunner.any_instance.stubs(:new_id)
        .returns("action-123", "session-123")
    end

    it "persists action and session identifiers on create" do
      instance.create

      state = state_file.read
      _(state[:last_action]).must_equal "create"
      _(state[:last_attempted_action]).must_equal "create"
      _(state[:last_action_id]).must_equal "action-123"
      _(state[:instance_session_id]).must_equal "session-123"
      _(state[:last_kitchen_run_id]).must_equal "run-123"
    end

    it "adds action and session identifiers to structured instance logs" do
      instance.create

      events = structured_io.string.lines.map { |line| JSON.parse(line) }
      action_events = events.select { |event| event["action"] == "create" }
      messages = action_events.map { |event| event["message"] }

      _(action_events).wont_be_empty
      _(messages).must_include "Creating <suite-platform>..."
      _(messages.any? { |message| message.start_with?("Finished creating <suite-platform> ") })
        .must_equal true
      action_events.each do |event|
        _(event["kitchen_run_id"]).must_equal "run-123"
        _(event["action_id"]).must_equal "action-123"
        _(event["instance_session_id"]).must_equal "session-123"
      end
    end

    describe "when the action fails" do
      let(:driver) { Kitchen::Driver::Dummy.new(fail_create: true) }

      it "adds action and session identifiers to structured failure logs" do
        _ { instance.create }.must_raise Kitchen::InstanceFailure

        events = structured_io.string.lines.map { |line| JSON.parse(line) }
        error_events = events.select { |event| event["level"] == "error" }

        _(error_events.map { |event| event["message"] })
          .must_include "Create failed on instance <suite-platform>."
        error_events.each do |event|
          _(event["kitchen_run_id"]).must_equal "run-123"
          _(event["action_id"]).must_equal "action-123"
          _(event["instance_session_id"]).must_equal "session-123"
        end
        _(state_file.read[:last_error]).must_equal "Kitchen::ActionFailed"
      end
    end
  end

  describe "#provisioner" do
    it "returns its provisioner" do
      _(instance.provisioner).must_equal provisioner
    end

    it "raises an ArgumentError if missing" do
      opts.delete(:provisioner)
      _ { Kitchen::Instance.new(opts) }.must_raise Kitchen::ClientError
    end

    it "sets Provisioner#instance to itself" do
      # it's mind-bottling
      _(instance.provisioner.instance).must_equal instance
    end
  end

  describe "#transport" do
    it "returns its transport" do
      _(instance.transport).must_equal transport
    end

    it "raises an ArgumentError if missing" do
      opts.delete(:transport)
      _ { Kitchen::Instance.new(opts) }.must_raise Kitchen::ClientError
    end

    it "sets Transport#instance to itself" do
      # it's mind-bottling
      _(instance.transport.instance).must_equal instance
    end
  end

  describe "#verifier" do
    it "returns its verifier" do
      _(instance.verifier).must_equal verifier
    end

    it "raises and ArgumentError if missing" do
      opts.delete(:verifier)
      _ { Kitchen::Instance.new(opts) }.must_raise Kitchen::ClientError
    end

    it "sets Verifier#instance to itself" do
      # it's mind-bottling
      _(instance.verifier.instance).must_equal instance
    end
  end

  describe "#state_file" do
    it "raises an ArgumentError if missing" do
      opts.delete(:state_file)
      _ { Kitchen::Instance.new(opts) }.must_raise Kitchen::ClientError
    end
  end

  it "#name returns it name" do
    _(instance.name).must_equal "suite-platform"
  end

  it "#to_str returns a string representation with its name" do
    _(instance.to_str).must_equal "<suite-platform>"
  end

  it "#login executes the transport's login_command" do
    conn = stub("connection")
    state_file.write(last_action: "create")
    transport.stubs(:connection).with(has_entries(last_action: "create"))
      .returns(conn)
    conn.stubs(:login_command)
      .returns(Kitchen::LoginCommand.new("echo", ["hello"], purple: true))
    Kernel.expects(:exec).with("echo", "hello", { purple: true })

    instance.login
  end

  it "#login raises a UserError if the instance is not created" do
    state_file.write({})

    _ { instance.login }.must_raise Kitchen::UserError
  end

  describe "#doctor_action" do
    it "runs the doctor on every plugin" do
      driver.expects(:doctor).returns(false)
      provisioner.expects(:doctor).returns(false)
      transport.expects(:doctor).returns(false)
      verifier.expects(:doctor).returns(false)

      instance.doctor_action
    end

    it "runs the remaining plugins after one reports a problem" do
      driver.stubs(:doctor).returns(true)
      provisioner.expects(:doctor).returns(false)
      transport.expects(:doctor).returns(false)
      verifier.expects(:doctor).returns(false)

      instance.doctor_action
    end

    it "returns false when no plugin reports a problem" do
      _(instance.doctor_action).must_equal false
    end

    it "returns true when a plugin reports a problem" do
      verifier.stubs(:doctor).returns(true)

      _(instance.doctor_action).must_equal true
    end
  end

  it "gives every live doctor plugin its own copy of the same state snapshot" do
    state_file.write(instance_session_id: "old")
    driver.expects(:doctor).with do |state|
      state[:instance_session_id].replace("mutated")
      state_file.write(instance_session_id: "replacement")
      true
    end.returns(false)
    [provisioner, transport, verifier].each do |plugin|
      plugin.expects(:doctor).with({ instance_session_id: "old" }).returns(false)
    end

    _(instance.doctor_live_action).must_equal true
  end

  describe "#status" do
    it "returns the driver status" do
      state_file.write(my_id: "instance-123")

      status = instance.status

      _(status[:live]).must_equal true
      _(status[:state]).must_equal "running"
      _(status[:resource_id]).must_equal "instance-123"
    end

    it "reports unknown when a driver has a legacy zero-argument status method" do
      driver.define_singleton_method(:status) { { live: true, state: "running" } }

      status = instance.status

      _(status[:live]).must_be_nil
      _(status[:state]).must_equal "unknown"
      _(status[:message]).must_match(/does not accept Kitchen state/)
    end

    it "reports unknown when a driver status check fails" do
      driver.define_singleton_method(:status) { |_state| raise "provider down" }

      status = instance.status

      _(status[:live]).must_be_nil
      _(status[:state]).must_equal "unknown"
      _(status[:error]).must_equal "RuntimeError"
      _(status[:message]).must_equal "provider down"
    end
  end

  describe "#diagnose" do
    it "returns a hash" do
      _(instance.diagnose).must_be_instance_of Hash
    end

    it "sets :platform key to platform's diagnose info" do
      platform.stubs(:diagnose).returns(a: "b")

      _(instance.diagnose[:platform]).must_equal({ a: "b" })
    end

    it "sets :platform key to :unknown if obj can't respond to #diagnose" do
      opts[:platform] = Class.new(platform.class) do
        undef_method :diagnose
      end.new(name: "whoop")

      _(instance.diagnose[:platform]).must_equal :unknown
    end

    it "sets :state_file key to state_file's diagnose info" do
      state_file.stubs(:diagnose).returns(a: "b")

      _(instance.diagnose[:state_file]).must_equal({ a: "b" })
    end

    it "sets :state_file key to :unknown if obj can't respond to #diagnose" do
      opts[:state_file] = Class.new(state_file.class) do
        undef_method :diagnose
      end.new

      _(instance.diagnose[:state_file]).must_equal :unknown
    end

    it "sets :provisioner key to provisioner's diagnose info" do
      provisioner.stubs(:diagnose).returns(a: "b")

      _(instance.diagnose[:provisioner]).must_equal({ a: "b" })
    end

    it "sets :provisioner key to :unknown if obj can't respond to #diagnose" do
      opts[:provisioner] = Class.new(provisioner.class) do
        undef_method :diagnose
      end.new

      _(instance.diagnose[:provisioner]).must_equal :unknown
    end

    it "sets :verifier key to verifier's diagnose info" do
      verifier.stubs(:diagnose).returns(a: "b")

      _(instance.diagnose[:verifier]).must_equal({ a: "b" })
    end

    it "sets :verifier key to :unknown if obj can't respond to #diagnose" do
      opts[:verifier] = Class.new(verifier.class) do
        undef_method :diagnose
      end.new({})

      _(instance.diagnose[:verifier]).must_equal :unknown
    end

    it "sets :transport key to transport's diagnose info" do
      transport.stubs(:diagnose).returns(a: "b")

      _(instance.diagnose[:transport]).must_equal({ a: "b" })
    end

    it "sets :transport key to :unknown if obj can't respond to #diagnose" do
      opts[:transport] = Class.new(transport.class) do
        undef_method :diagnose
      end.new

      _(instance.diagnose[:transport]).must_equal :unknown
    end
  end

  describe "#diagnose_plugins" do
    it "returns a hash" do
      _(instance.diagnose_plugins).must_be_instance_of Hash
    end

    it "sets :driver key to driver's plugin_diagnose info" do
      driver.class.stubs(:diagnose).returns(a: "b")

      _(instance.diagnose_plugins[:driver]).must_equal(
        { name: "Dummy",
        a: "b" }
      )
    end

    it "sets :driver key to :unknown if class doesn't have #diagnose" do
      opts[:driver] = Class.new(driver.class) do
        undef_method :diagnose_plugin
      end.new({})

      _(instance.diagnose_plugins[:driver]).must_equal(:unknown)
    end

    it "sets :provisioner key to provisioner's plugin_diagnose info" do
      provisioner.class.stubs(:diagnose).returns(a: "b")

      _(instance.diagnose_plugins[:provisioner]).must_equal(
        { name: "Dummy",
        a: "b" }
      )
    end

    it "sets :provisioner key to :unknown if class doesn't have #diagnose" do
      opts[:provisioner] = Class.new(driver.class) do
        undef_method :diagnose_plugin
      end.new({})

      _(instance.diagnose_plugins[:provisioner]).must_equal(:unknown)
    end

    it "sets :verifier key to verifier's plugin_diagnose info" do
      verifier.class.stubs(:diagnose).returns(a: "b")

      _(instance.diagnose_plugins[:verifier]).must_equal(
        { name: "Dummy",
        a: "b" }
      )
    end

    it "sets :verifier key to :unknown if class doesn't have #diagnose" do
      opts[:verifier] = Class.new(verifier.class) do
        undef_method :diagnose_plugin
      end.new({})

      _(instance.diagnose_plugins[:verifier]).must_equal(:unknown)
    end

    it "sets :transport key to transport's plugin_diagnose info" do
      transport.class.stubs(:diagnose).returns(a: "b")

      _(instance.diagnose_plugins[:transport]).must_equal(
        { name: "Dummy",
        a: "b" }
      )
    end

    it "sets :transport key to :unknown if class doesn't have #diagnose" do
      opts[:transport] = Class.new(transport.class) do
        undef_method :diagnose_plugin
      end.new({})

      _(instance.diagnose_plugins[:transport]).must_equal(:unknown)
    end
  end

  describe "performing actions" do
    describe "#create" do
      describe "with no state" do
        it "calls Driver#create with empty state hash" do
          driver.expects(:create).with({})

          instance.create
        end

        it "writes the state file with last_action" do
          instance.create

          _(state_file.read[:last_action]).must_equal "create"
        end

        it "logs the action start" do
          instance.create

          _(logger_io.string).must_match regex_for("Creating #{instance.to_str}")
        end

        it "logs the action finish" do
          instance.create

          _(logger_io.string)
            .must_match regex_for("Finished creating #{instance.to_str}")
        end

        it "calls lifecycle hooks" do
          lifecycle_hooks.expects(:run).with(:create, :pre)
          lifecycle_hooks.expects(:run).with(:create, :post)
          lifecycle_hooks.expects(:run).with(:create, :finally)

          instance.create
        end
      end

      describe "with last_action of create" do
        before { state_file.write(last_action: "create") }

        it "calls Driver#create with state hash" do
          driver.expects(:create)
            .with { |state| state[:last_action] == "create" }

          instance.create
        end

        it "writes the state file with last_action" do
          instance.create

          _(state_file.read[:last_action]).must_equal "create"
        end
      end
    end

    describe "#converge" do
      describe "with no state" do
        it "calls Driver#create and Provisioner#call with empty state hash" do
          driver.expects(:create).with({})
          provisioner.expects(:check_license)
          provisioner.expects(:call)
            .with { |state| state[:last_action] == "create" }

          instance.converge
        end

        it "writes the state file with last_action" do
          instance.converge

          _(state_file.read[:last_action]).must_equal "converge"
        end

        it "logs the action start" do
          instance.converge

          _(logger_io.string)
            .must_match regex_for("Converging #{instance.to_str}")
        end

        it "logs the action finish" do
          instance.converge

          _(logger_io.string)
            .must_match regex_for("Finished converging #{instance.to_str}")
        end

        it "calls lifecycle hooks" do
          lifecycle_hooks.expects(:run).with(:create, :pre)
          lifecycle_hooks.expects(:run).with(:create, :post)
          lifecycle_hooks.expects(:run).with(:create, :finally)
          lifecycle_hooks.expects(:run).with(:converge, :pre)
          lifecycle_hooks.expects(:run).with(:converge, :post)
          lifecycle_hooks.expects(:run).with(:converge, :finally)

          instance.converge
        end
      end

      describe "with last action of create" do
        before { state_file.write(last_action: "create") }

        it "calls Provisioner#call with state hash" do
          provisioner.expects(:call)
            .with { |state| state[:last_action] == "create" }

          instance.converge
        end

        it "writes the state file with last_action" do
          instance.converge

          _(state_file.read[:last_action]).must_equal "converge"
        end

        it "calls lifecycle hooks" do
          lifecycle_hooks.expects(:run).with(:converge, :pre)
          lifecycle_hooks.expects(:run).with(:converge, :post)
          lifecycle_hooks.expects(:run).with(:converge, :finally)

          instance.converge
        end
      end

      describe "with last action of converge" do
        before { state_file.write(last_action: "converge") }

        it "calls Provisioner#call with state hash" do
          provisioner.expects(:call)
            .with { |state| state[:last_action] == "converge" }

          instance.converge
        end

        it "writes the state file with last_action" do
          instance.converge

          _(state_file.read[:last_action]).must_equal "converge"
        end
      end
    end

    describe "#setup" do
      describe "with no state" do
        it "calls create and converge with empty state hash" do
          driver.expects(:create).with({})
          provisioner.expects(:call)
            .with { |state| state[:last_action] == "create" }
          driver.expects(:setup)
            .with { |state| state[:last_action] == "converge" }
            .never

          instance.setup
        end

        it "writes the state file with last_action" do
          instance.setup

          _(state_file.read[:last_action]).must_equal "setup"
        end

        it "logs the action start" do
          instance.setup

          _(logger_io.string)
            .must_match regex_for("Setting up #{instance.to_str}")
        end

        it "logs the action finish" do
          instance.setup

          _(logger_io.string)
            .must_match regex_for("Finished setting up #{instance.to_str}")
        end
      end

      describe "with last action of create" do
        before { state_file.write(last_action: "create") }

        it "calls Provisioner#call with state hash" do
          provisioner.expects(:call)
            .with { |state| state[:last_action] == "create" }
          driver.expects(:setup)
            .with { |state| state[:last_action] == "converge" }
            .never

          instance.setup
        end

        it "writes the state file with last_action" do
          instance.setup

          _(state_file.read[:last_action]).must_equal "setup"
        end
      end

      describe "with last action of converge" do
        before { state_file.write(last_action: "converge") }

        it "calls nothing with state hash" do
          driver.expects(:setup)
            .with { |state| state[:last_action] == "converge" }
            .never

          instance.setup
        end

        it "writes the state file with last_action" do
          instance.setup

          _(state_file.read[:last_action]).must_equal "setup"
        end
      end

      describe "with last action of setup" do
        before { state_file.write(last_action: "setup") }

        it "calls nothing with state hash" do
          driver.expects(:setup)
            .with { |state| state[:last_action] == "setup" }
            .never

          instance.setup
        end

        it "writes the state file with last_action" do
          instance.setup

          _(state_file.read[:last_action]).must_equal "setup"
        end
      end
    end

    describe "#verify" do
      describe "with no state" do
        it "calls create, converge, and verify with empty state hash" do
          driver.expects(:create).with({})
          provisioner.expects(:call)
            .with { |state| state[:last_action] == "create" }
          driver.expects(:setup)
            .with { |state| state[:last_action] == "converge" }
            .never
          verifier.expects(:call)
            .with { |state| state[:last_action] == "setup" }

          instance.verify
        end

        it "writes the state file with last_action" do
          instance.verify

          _(state_file.read[:last_action]).must_equal "verify"
        end

        it "logs the action start" do
          instance.verify

          _(logger_io.string)
            .must_match regex_for("Verifying #{instance.to_str}")
        end

        it "logs the action finish" do
          instance.verify

          _(logger_io.string)
            .must_match regex_for("Finished verifying #{instance.to_str}")
        end
      end

      describe "with last of create" do
        before { state_file.write(last_action: "create") }

        it "calls converge, and verify with state hash" do
          provisioner.expects(:call)
            .with { |state| state[:last_action] == "create" }
          driver.expects(:setup)
            .with { |state| state[:last_action] == "converge" }
            .never
          verifier.expects(:call)
            .with { |state| state[:last_action] == "setup" }

          instance.verify
        end

        it "writes the state file with last_action" do
          instance.verify

          _(state_file.read[:last_action]).must_equal "verify"
        end
      end

      describe "with last of converge" do
        before { state_file.write(last_action: "converge") }

        it "calls Verifier#call with state hash" do
          driver.expects(:setup)
            .with { |state| state[:last_action] == "converge" }
            .never
          verifier.expects(:call)
            .with { |state| state[:last_action] == "setup" }

          instance.verify
        end

        it "writes the state file with last_action" do
          instance.verify

          _(state_file.read[:last_action]).must_equal "verify"
        end
      end

      describe "with last of setup" do
        before { state_file.write(last_action: "setup") }

        it "calls Verifier#call with state hash" do
          verifier.expects(:call)
            .with { |state| state[:last_action] == "setup" }

          instance.verify
        end

        it "writes the state file with last_action" do
          instance.verify

          _(state_file.read[:last_action]).must_equal "verify"
        end
      end

      describe "with last of verify" do
        before { state_file.write(last_action: "verify") }

        it "calls Verifier#call with state hash" do
          verifier.expects(:call)
            .with { |state| state[:last_action] == "verify" }

          instance.verify
        end

        it "writes the state file with last_action" do
          instance.verify

          _(state_file.read[:last_action]).must_equal "verify"
        end
      end
    end

    describe "#destroy" do
      describe "with no state" do
        it "calls Driver#destroy with empty state hash" do
          driver.expects(:destroy).with({})

          instance.destroy
        end

        it "destroys the state file" do
          state_file.expects(:destroy)

          instance.destroy
        end

        it "logs the action start" do
          instance.destroy

          _(logger_io.string)
            .must_match regex_for("Destroying #{instance.to_str}")
        end

        it "logs the create finish" do
          instance.destroy

          _(logger_io.string)
            .must_match regex_for("Finished destroying #{instance.to_str}")
        end
      end

      %i{create converge setup verify}.each do |action|
        describe "with last_action of #{action}" do
          before { state_file.write(last_action: action) }

          it "calls Driver#create with state hash" do
            driver.expects(:destroy)
              .with { |state| state[:last_action] == action }

            instance.destroy
          end

          it "destroys the state file" do
            state_file.expects(:destroy)

            instance.destroy
          end
        end
      end
    end

    describe "#test" do
      describe "with no state" do
        it "calls destroy, create, converge, setup, verify, destroy" do
          driver.expects(:destroy)
          driver.expects(:create)
          provisioner.expects(:call)
          verifier.expects(:call)
          driver.expects(:destroy)

          instance.test
        end

        it "logs the action start" do
          instance.test

          _(logger_io.string)
            .must_match regex_for("Testing #{instance.to_str}")
        end

        it "logs the action finish" do
          instance.test

          _(logger_io.string)
            .must_match regex_for("Finished testing #{instance.to_str}")
        end
      end

      %i{create converge setup verify}.each do |action|
        describe "with last action of #{action}" do
          before { state_file.write(last_action: action) }

          it "calls destroy, create, converge, setup, verify, destroy" do
            driver.expects(:destroy)
            driver.expects(:create)
            provisioner.expects(:call)
            verifier.expects(:call)
            driver.expects(:destroy)

            instance.test
          end
        end
      end

      describe "with destroy mode of never" do
        it "calls destroy, create, converge, setup, verify" do
          driver.expects(:destroy).once
          driver.expects(:create)
          provisioner.expects(:call)
          verifier.expects(:call)

          instance.test(:never)
        end
      end

      describe "with destroy mode of always" do
        it "records a failed outcome after a final destroy hook raises" do
          Kitchen.stubs(:run_id).returns("test-with-failing-hook")
          failure = IOError.new("Final destroy hook failed")
          opts[:lifecycle_hooks] = Kitchen::LifecycleHooks.new({ post_destroy: ["check cleanup"] }, state_file)
          Kitchen::LifecycleHook::Local.any_instance.expects(:run_command).twice.returns(nil).then.raises(failure)

          assert_same failure, assert_raises(IOError) { instance.test(:always) }

          events = structured_io.string.lines.map { |line| JSON.parse(line) }
          running, failed = events.select { |event| event.key?("test_outcome") }
          assert_equal "running", running["test_outcome"]
          assert_equal "failed", failed["test_outcome"]
          assert_equal "test-with-failing-hook", failed["kitchen_run_id"]
          assert_equal "Final destroy hook failed", failed["message"]
          assert_equal failed, events.last
          assert_includes logger_io.string, "Finished testing"
          refute_includes logger_io.string, failure.message
        end

        it "records success after final cleanup" do
          Kitchen.stubs(:run_id).returns("test-with-cleanup")

          instance.test(:always)

          events = structured_io.string.lines.map { |line| JSON.parse(line) }
          assert_match(/Finished destroying/, events[-2]["message"])
          assert_equal "passed", events.last["test_outcome"]
          assert_equal "test-with-cleanup", events.last["kitchen_run_id"]
          refute_includes logger_io.string, "Test passed on instance"
        end

        it "calls destroy at even when action fails" do
          driver.expects(:destroy)
          driver.expects(:create)
          provisioner.expects(:call).raises(Kitchen::ActionFailed)
          driver.expects(:destroy)

          begin
            instance.test(:always)
          rescue # rubocop:disable Lint/HandleExceptions
          end
        end
      end

      describe "with destroy mode of passing" do
        it "doesn't call Driver#destroy at when action fails" do
          driver.stubs(:create).raises(Kitchen::ActionFailed)

          driver.expects(:destroy).once

          begin
            instance.test(:passing)
          rescue # rubocop:disable Lint/HandleExceptions
          end
        end
      end
    end

    describe "#build" do
      it "replaces the prior instance and destroys the verified source after publishing" do
        state_file.write(last_action: "verify")
        lifecycle = sequence("build")
        driver.expects(:destroy).in_sequence(lifecycle)
        driver.expects(:create).in_sequence(lifecycle)
        provisioner.expects(:call).in_sequence(lifecycle)
        verifier.expects(:call).in_sequence(lifecycle)
        driver.expects(:publish).with(has_entries(last_action: "verify")).in_sequence(lifecycle)
        driver.expects(:destroy).in_sequence(lifecycle)

        instance.build
      end

      it "keeps the verified source when publication fails" do
        driver.expects(:destroy).once
        driver.expects(:publish).raises(Kitchen::UserError, "publication failed")

        _ { instance.build }.must_raise Kitchen::ActionFailed
        _(state_file.read[:last_action]).must_equal "verify"
      end

      it "skips publishing and keeps the source when verification fails" do
        driver.expects(:destroy).once
        verifier.expects(:call).raises(Kitchen::ActionFailed, "verification failed")
        driver.expects(:publish).never

        _ { instance.build }.must_raise Kitchen::InstanceFailure
        _(state_file.read[:last_action]).must_equal "setup"
      end

      it "rejects drivers with only legacy packaging before destroying anything" do
        driver.expects(:package).never
        driver.expects(:destroy).never

        _ { instance.build }.must_raise Kitchen::ActionFailed
      end

      it "keeps cleanup pending when a hook prevents teardown after publication" do
        opts[:lifecycle_hooks] = Kitchen::LifecycleHooks.new({ pre_destroy: ["prepare cleanup"] }, state_file)
        Kitchen::LifecycleHook::Local.any_instance.expects(:run_command).twice.returns(nil).then.raises(IOError, "stop")
        driver.expects(:publish).once
        _ { instance.build }.must_raise IOError
        error = _ { instance.publish }.must_raise Kitchen::ActionFailed
        _(error.message).must_include "kitchen destroy"
        _(state_file.read[:my_id]).wont_be_nil
      end

      it "retains the failed teardown without publishing again" do
        driver.expects(:destroy).twice.returns(nil).then.raises(Kitchen::ActionFailed, "cleanup failed")
        driver.expects(:publish).once
        _ { instance.build }.must_raise Kitchen::InstanceFailure
        _(state_file.read[:last_attempted_action]).must_equal "destroy"
        _ { instance.publish }.must_raise Kitchen::ActionFailed
      end

      it "keeps a replacement instance created during publication" do
        driver.expects(:destroy).once
        replacement = { last_action: "create", instance_session_id: "replacement" }
        state_store = state_file
        driver.define_singleton_method(:publish) { |_state| state_store.write(replacement) }

        error = _ { instance.build }.must_raise Kitchen::ActionFailed
        _(error.message).must_include "Instance changed during publication"
        _(state_file.read).must_equal replacement
      end
    end

    it "reads the snapshot under the Core lock while the driver owns its lifecycle lock" do
      store = state_file
      store.write(my_id: "stale")
      locked = false
      store.define_singleton_method(:with_publication_lock) do |&block|
        locked = true
        write(my_id: "current")
        block.call
      ensure
        locked = false
      end
      driver.define_singleton_method(:with_instance_lifecycle) do |&block|
        raise "nested lifecycle lock" if @held

        @held = true
        block.call
      ensure
        @held = false
      end
      driver.define_singleton_method(:package) do |state|
        with_instance_lifecycle { [locked, state.fetch(:my_id)] }
      end

      _(instance.package_action).must_equal [true, "current"]
      _(locked).must_equal false
    end

    %i{create converge setup destroy}.each do |phase|
      it "revokes publication before a failed pre_#{phase} hook without rewriting history" do
        state_file.write(last_action: "verify", last_action_id: "pass")
        opts[:lifecycle_hooks] = Kitchen::LifecycleHooks.new({ :"pre_#{phase}" => ["change guest"] }, state_file)
        Kitchen::LifecycleHook::Local.any_instance.expects(:run_command).raises(IOError, "interrupted")
        driver.expects(:publish).never

        _ { instance.public_send(phase) }.must_raise IOError
        _(state_file.read.values_at(:last_action, :last_action_id)).must_equal %w{verify pass}
        _ { instance.publish }.must_raise Kitchen::ActionFailed
      end
    end

    %i{pre_destroy finally_destroy}.each do |hook|
      it "keeps publication disabled after #{hook} runs despite a driver veto" do
        state_file.write(last_action: "verify")
        opts[:lifecycle_hooks] = Kitchen::LifecycleHooks.new({ hook => ["change guest"] }, state_file)
        Kitchen::LifecycleHook::Local.any_instance.expects(:run_command)
        driver.expects(:destroy).raises(Kitchen::ManagedVMLifecycle::StateUnchanged, "pending")
        driver.expects(:publish).never

        _ { instance.destroy }.must_raise Kitchen::ManagedVMFailure
        _ { instance.publish }.must_raise Kitchen::ActionFailed
      end
    end

    it "preserves the pass when all cleanup hooks are filtered out and the driver vetoes" do
      original = { last_action: "verify", last_action_id: "pass" }
      state_file.write(original)
      skipped = [{ local: "change guest", excludes: [platform.name] }]
      opts[:lifecycle_hooks] = Kitchen::LifecycleHooks.new({ pre_destroy: skipped, finally_destroy: skipped }, state_file)
      Kitchen::LifecycleHook::Local.any_instance.expects(:run_command).never
      driver.expects(:destroy).raises(Kitchen::ManagedVMLifecycle::StateUnchanged, "pending")

      _ { instance.destroy }.must_raise Kitchen::ManagedVMFailure
      _(state_file.read).must_equal original
    end

    it "does not roll back a driver checkpoint on a refused destroy" do
      state_file.write(last_action: "verify")
      store = state_file
      driver.define_singleton_method(:destroy) do |state|
        store.write(state.merge(recovery: "pending"))
        raise Kitchen::ManagedVMLifecycle::StateUnchanged, "stop"
      end
      driver.expects(:publish).never

      _ { instance.destroy }.must_raise Kitchen::ManagedVMFailure
      _(state_file.read[:recovery]).must_equal "pending"
      _ { instance.publish }.must_raise Kitchen::ActionFailed
    end

    describe "#publish" do
      it "publishes a verified instance without changing its lifecycle state" do
        state_file.write(last_action: "verify")
        driver.expects(:publish).with({ last_action: "verify" }).returns("artifact")
        driver.expects(:destroy).never

        _(instance.publish).must_equal "artifact"
        _(state_file.read).must_equal({ last_action: "verify" })
      end

      it "makes verifier connection changes visible to post and finally hooks" do
        state_file.write(last_action: "setup", hostname: "before")
        opts[:lifecycle_hooks] = Kitchen::LifecycleHooks.new({ post_verify: ["post"], finally_verify: ["final"] }, state_file)
        verifier.define_singleton_method(:call) { |state| state[:hostname] = "after" }
        Kitchen::LifecycleHook::Local.any_instance.expects(:run_command).twice.with do |_, options|
          options[:environment]["KITCHEN_INSTANCE_HOSTNAME"] == "after"
        end
        instance.verify
      end

      it "refuses an earlier pass while the next verification is running" do
        state_file.write(last_action: "verify")
        driver.expects(:publish).never
        subject = instance
        lifecycle_hooks.define_singleton_method(:run_with_hooks) do |*, &block|
          subject.publish
          block.call
        end
        _ { instance.verify }.must_raise Kitchen::InstanceFailure
      end

      it "allows a retry after an upload failure without another verification" do
        state_file.write(last_action: "verify", instance_session_id: "source")
        driver.expects(:publish).twice.raises(Kitchen::ActionFailed, "upload failed").then.returns("artifact")
        _ { instance.publish }.must_raise Kitchen::ActionFailed
        _(instance.publish).must_equal "artifact"
        _(state_file.read[:instance_session_id]).must_equal "source"
      end

      it "requires a successful verification, including after a failed reverify" do
        state_file.write(last_action: "verify", last_error: "Kitchen::ActionFailed")
        driver.expects(:publish).never

        error = _ { instance.publish }.must_raise Kitchen::ActionFailed
        _(error.message).must_include "Run kitchen verify successfully"
      end
    end

    describe "#remote_exec" do
      before { state_file.write(last_action: "create") }

      it "calls Transport#execute with command" do
        connection = mock("connection")
        connection.expects(:execute).with("uptime")
        transport.stubs(:connection).yields(connection)

        instance.remote_exec("uptime")
      end
    end

    %i{create converge setup verify test}.each do |action|
      describe "#{action} on driver crash with ActionFailed" do
        before do
          driver.stubs(:create).raises(Kitchen::ActionFailed, "death")
        end

        it "write the state file with last action" do
          begin
            instance.public_send(action)
          rescue Kitchen::Error
            true # no need to act here
          end

          _(state_file.read[:last_action]).must_be_nil
        end

        it "raises an InstanceFailure" do
          _ { instance.public_send(action) }
            .must_raise Kitchen::InstanceFailure
        end

        it "populates the InstanceFailure message" do
          instance.public_send(action)
        rescue Kitchen::Error => e
          _(e.message)
            .must_match regex_for("Create failed on instance #{instance.to_str}")
        end

        it "logs the failure" do
          begin
            instance.public_send(action)
          rescue Kitchen::Error
            true # no need to act here
          end

          _(logger_io.string)
            .must_match regex_for("Create failed on instance #{instance.to_str}")
        end
      end

      describe "on driver crash with unexpected exception class" do
        before do
          driver.stubs(:create).raises(RuntimeError, "watwat")
        end

        it "write the state file with last action" do
          begin
            instance.public_send(action)
          rescue Kitchen::Error
            true # no need to act here
          end

          _(state_file.read[:last_action]).must_be_nil
        end

        it "raises an ActionFailed" do
          _ { instance.public_send(action) }
            .must_raise Kitchen::ActionFailed
        end

        it "populates the ActionFailed message" do
          instance.public_send(action)
        rescue Kitchen::Error => e
          _(e.message)
            .must_match regex_for("Failed to complete #create action: [watwat]")
        end

        it "logs the failure" do
          begin
            instance.public_send(action)
          rescue Kitchen::Error
            true # no need to act here
          end

          _(logger_io.string)
            .must_match regex_for("Create failed on instance #{instance.to_str}")
        end
      end
    end

    describe "when the state file cannot be loaded" do
      let(:state_file) do
        mock("state_file").tap do |sf|
          sf.expects(:read).raises(Kitchen::StateFileLoadError, "invalid state")
          sf.expects(:write).never
        end
      end

      it "raises an ActionFailed with the state error as original" do
        error = _ { instance.send(:action, :create) {} }
          .must_raise Kitchen::ActionFailed

        _(error.message)
          .must_match regex_for("Failed to complete #create action: [invalid state]")
        _(error.original).must_be_kind_of Kitchen::StateFileLoadError
      end
    end

    describe "crashes preserve last action for desired verify action" do
      before do
        verifier.stubs(:call).raises(Kitchen::ActionFailed, "death")
      end

      %i{create converge setup}.each do |action|
        it "for last state #{action}" do
          state_file.write(last_action: action.to_s)
          begin
            instance.verify
          rescue Kitchen::Error
            true # no need to act here
          end

          _(state_file.read[:last_action]).must_equal "setup"
        end
      end

      it "for last state verify" do
        state_file.write(last_action: "verify")
        begin
          instance.verify
        rescue Kitchen::Error
          true # no need to act here
        end

        _(state_file.read[:last_action]).must_equal "verify"
      end
    end

    describe "on plugins with serial actions" do
      let(:driver) { SerialDummyDriver.new({}) }
      let(:verifier) { SerialDummyVerifier.new({}) }

      it "runs in a synchronized block for serial actions" do
        # require "byebug"; byebug

        instance.test
        _(driver.action_in_mutex[:create]).must_equal true
        _(verifier.action_in_mutex[:verify]).must_equal true
        _(driver.action_in_mutex[:destroy]).must_equal true
      end
    end
  end

  describe Kitchen::Instance::FSM do
    let(:fsm) { Kitchen::Instance::FSM }

    describe ".actions" do
      it "passing nils returns destroy" do
        _(fsm.actions(nil, nil)).must_equal [:destroy]
      end

      it "accepts a string for desired argument" do
        _(fsm.actions(nil, "create")).must_equal [:create]
      end

      it "accepts a symbol for desired argument" do
        _(fsm.actions(nil, :create)).must_equal [:create]
      end

      it "starting from no state to create returns create" do
        _(fsm.actions(nil, :create)).must_equal [:create]
      end

      it "starting from :create to create returns create" do
        _(fsm.actions(:create, :create)).must_equal [:create]
      end

      it "starting from no state to converge returns create, converge" do
        _(fsm.actions(nil, :converge)).must_equal %i{create converge}
      end

      it "starting from create to converge returns converge" do
        _(fsm.actions(:create, :converge)).must_equal [:converge]
      end

      it "starting from converge to converge returns converge" do
        _(fsm.actions(:converge, :converge)).must_equal [:converge]
      end

      it "starting from no state to setup returns create, converge, setup" do
        _(fsm.actions(nil, :setup)).must_equal %i{create converge setup}
      end

      it "starting from create to setup returns converge, setup" do
        _(fsm.actions(:create, :setup)).must_equal %i{converge setup}
      end

      it "starting from converge to setup returns setup" do
        _(fsm.actions(:converge, :setup)).must_equal [:setup]
      end

      it "starting from setup to setup return setup" do
        _(fsm.actions(:setup, :setup)).must_equal [:setup]
      end

      it "starting from no state to verify returns create, converge, setup, verify" do
        _(fsm.actions(nil, :verify)).must_equal %i{create converge setup verify}
      end

      it "starting from create to verify returns converge, setup, verify" do
        _(fsm.actions(:create, :verify)).must_equal %i{converge setup verify}
      end

      it "starting from converge to verify returns setup, verify" do
        _(fsm.actions(:converge, :verify)).must_equal %i{setup verify}
      end

      it "starting from setup to verify returns verify" do
        _(fsm.actions(:setup, :verify)).must_equal [:verify]
      end

      it "starting from verify to verify returns verify" do
        _(fsm.actions(:verify, :verify)).must_equal [:verify]
      end

      %i{verify setup converge}.each do |s|
        it "starting from #{s} to create returns create" do
          _(fsm.actions(s, :create)).must_equal [:create]
        end
      end

      %i{verify setup}.each do |s|
        it "starting from #{s} to converge returns converge" do
          _(fsm.actions(s, :converge)).must_equal [:converge]
        end
      end

      it "starting from verify to setup returns setup" do
        _(fsm.actions(:verify, :setup)).must_equal [:setup]
      end
    end
  end

  def regex_for(string)
    Regexp.new(Regexp.escape(string))
  end
end
