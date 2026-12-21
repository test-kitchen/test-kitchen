require "minitest/autorun"
require "mocha/minitest"
require "tmpdir"
require "kitchen"
require "kitchen/command"
require "kitchen/driver/dummy"
require "kitchen/provisioner/dummy"
require "kitchen/transport/dummy"
require "kitchen/verifier/dummy"

class ManagedVMSpecDriver < Kitchen::Driver::Dummy
  attr_accessor :managed_vm_adapter, :lock_path

  def with_instance_lifecycle
    File.open(lock_path, File::RDWR | File::CREAT, 0o600) do |file|
      file.flock(File::LOCK_EX)
      yield
    end
  end

  def create(_state)
    raise "managed VM creation should use the adapter"
  end

  def destroy(_state)
    raise "managed VM removal should use the adapter"
  end
end

describe Kitchen::ManagedVMLifecycle do
  let(:adapter_class) do
    Class.new do
      attr_accessor :lookup_result, :lookup_results, :removal_results, :create_result, :cleanup_error, :locator, :recovery_record, :start_error, :prepare_error
      attr_reader :events

      def initialize(state_file)
        @state_file = state_file
        @events = []
        @locator = "planned-vm"
      end

      def recover(_state)
        recovery_record
      end

      def prepare(_state)
        raise Kitchen::ActionFailed, prepare_error if prepare_error

        locator
      end

      def lookup(reference, confirmed:, **)
        events << [:lookup, reference, confirmed]
        return lookup_results.shift unless lookup_results.nil? || lookup_results.empty?

        lookup_result
      end

      def create(_record, &_checkpoint)
        events << [:create, @state_file.read.fetch(:managed_vm).fetch(:current)]
        self.lookup_result = create_result if lookup_result == :replay
        create_result
      end

      def start(id, _record, state, &_checkpoint)
        events << [:start, id, @state_file.read.fetch(:managed_vm).fetch(:current)]
        raise Kitchen::ActionFailed, start_error if start_error

        state[:hostname] = "guest.test"
      end

      def remove(id, _record, &_checkpoint)
        events << [:remove, id]
        self.lookup_results = removal_results
        self.lookup_result = :absent
        nil
      end

      def cleanup(record, &_checkpoint)
        events << [:cleanup, record.fetch(:locator)]
        raise Kitchen::ActionFailed, cleanup_error if cleanup_error
      end
    end
  end

  before do
    @directory = Dir.mktmpdir
    @state_file = Kitchen::StateFile.new(@directory, "default-ubuntu")
    @adapter = adapter_class.new(@state_file)
  end

  after do
    FileUtils.remove_entry(@directory)
  end

  def instance(driver: nil, hooks: {})
    unless driver
      driver = ManagedVMSpecDriver.new
      driver.managed_vm_adapter = @adapter
      driver.lock_path = File.join(@directory, "lifecycle.lock")
    end
    Kitchen::Instance.new(
      suite: Kitchen::Suite.new(name: "default"),
      platform: Kitchen::Platform.new(name: "ubuntu"),
      driver: driver,
      lifecycle_hooks: Kitchen::LifecycleHooks.new(hooks, @state_file),
      provisioner: Kitchen::Provisioner::Dummy.new,
      transport: Kitchen::Transport::Dummy.new,
      verifier: Kitchen::Verifier::Dummy.new,
      state_file: @state_file
    )
  end

  it "identifies a provider lookup failure raised while creating a managed VM" do
    @adapter.create_result = nil
    @adapter.expects(:lookup).raises(Kitchen::ActionFailed, "provider inventory unavailable")

    error = _ { instance.create }.must_raise Kitchen::ManagedVMFailure

    _(Kitchen::FailureGuidance.code_for(error)).must_equal "vm_lookup"
    _(@state_file.read.dig(:managed_vm, :current, :locator)).must_equal "planned-vm"
  end

  it "saves the locator before create and the confirmed ID before boot" do
    @adapter.create_result = @adapter.lookup_result = "stable-id"
    @state_file.write(last_action: "destroy")

    instance.create

    _(@adapter.events).must_equal([
      [:create, { locator: "planned-vm" }],
      [:lookup, "stable-id", true],
      [:start, "stable-id", { locator: "planned-vm", id: "stable-id" }],
    ])
    _(@state_file.read[:last_action]).must_equal "create"
    _(@state_file.read[:hostname]).must_equal "guest.test"
  end

  it "recovers an interrupted create without creating another VM" do
    first = instance
    error = assert_raises(Kitchen::InstanceFailure) { first.create }
    _(error.message).must_include "Kitchen could not create default-ubuntu."
    _(error.message).must_include "kitchen create default-ubuntu"
    _(@state_file.read[:last_action]).must_be_nil

    @adapter.lookup_result = "recovered-id"
    instance.create

    _(@adapter.events.map(&:first)).must_equal %i{create lookup lookup start}
    _(@adapter.events.last).must_equal [
      :start, "recovered-id", { locator: "planned-vm", id: "recovered-id" }
    ]
  end

  it "retains the confirmed ID when the provider inventory is unresolved" do
    @adapter.create_result = "stable-id"
    assert_raises(Kitchen::InstanceFailure) { instance.create }
    assert_raises(Kitchen::InstanceFailure) { instance.create }
    assert_raises(Kitchen::InstanceFailure) { instance.destroy }

    _(@adapter.events.map(&:first)).must_equal %i{create lookup lookup lookup}
    _(@state_file.read[:managed_vm][:current]).must_equal({ locator: "planned-vm", id: "stable-id" })
  end

  it "polls through uncertain registration without repeating create" do
    @adapter.create_result = "stable-id"
    @adapter.lookup_results = [[:uncertain, "Still registering."], "stable-id"]

    instance.create

    _(@adapter.events.map(&:first)).must_equal %i{create lookup lookup start}
  end

  it "retains the checkpoint and explains the uncertainty when the deadline expires" do
    @adapter.create_result = "stable-id"
    @adapter.lookup_result = [:uncertain, "The VM is still registering."]
    Kitchen::ManagedVMLifecycle.any_instance.stubs(:monotonic_time).returns(0, 0, 31)

    error = assert_raises(Kitchen::ManagedVMFailure) { instance.create }

    _(error.message).must_include "Timed out"
    _(error.message).must_include "The VM is still registering."
    _(@adapter.events.map(&:first)).must_equal %i{create lookup}
    _(@state_file.read.dig(:managed_vm, :current, :id)).must_equal "stable-id"
  end

  it "waits for confirmed absence after requesting deletion" do
    @adapter.create_result = @adapter.lookup_result = "stable-id"
    instance.create
    @adapter.removal_results = ["stable-id", :absent]

    instance.destroy

    _(@adapter.events.map(&:first).last(4)).must_equal %i{remove lookup lookup cleanup}
  end

  it "reuses the saved locator when the driver confirms create can be replayed" do
    assert_raises(Kitchen::InstanceFailure) { instance.create }
    @adapter.lookup_result = :replay
    @adapter.create_result = "recovered-id"

    instance.create

    creates = @adapter.events.select { |event| event.first == :create }
    _(creates).must_equal [[:create, { locator: "planned-vm" }]] * 2
    _(@state_file.read[:last_action]).must_equal "create"
  end

  it "retries cleanup after deletion and removes state on success" do
    @adapter.create_result = @adapter.lookup_result = "stable-id"
    instance.create
    @adapter.cleanup_error = "The box is still in use. Close the other process."

    error = assert_raises(Kitchen::InstanceFailure) { instance.destroy }
    _(error.message).must_include "Kitchen could not destroy default-ubuntu."
    _(error.message).must_include "Close the other process."
    _(@state_file.read[:last_action]).must_equal "create"

    @adapter.cleanup_error = nil
    instance.destroy

    _(@adapter.events.count { |event| event.first == :remove }).must_equal 1
    _(@adapter.events.count { |event| event.first == :cleanup }).must_equal 2
    _(@adapter.events.count { |event| event.first == :lookup }).must_equal 3
    _(File.exist?(@state_file.path)).must_equal false
  end

  it "preserves prior cleanup when a later create replaces a removed VM" do
    @adapter.create_result = @adapter.lookup_result = "original-id"
    instance.create
    @adapter.cleanup_error = "Close the other process."
    assert_raises(Kitchen::InstanceFailure) { instance.destroy }

    @adapter.locator = "replacement-name"
    @adapter.create_result = @adapter.lookup_result = "replacement-id"
    instance.create
    saved = @state_file.read.fetch(:managed_vm)
    _(saved.fetch(:current).fetch(:id)).must_equal "replacement-id"
    _(saved.fetch(:cleanup).map { |record| record.fetch(:id) }).must_equal ["original-id"]

    @adapter.cleanup_error = nil
    instance.destroy
    _(@adapter.events.select { |event| event.first == :remove }).must_equal [
      [:remove, "original-id"], [:remove, "replacement-id"]
    ]
  end

  it "uses the recovery locator when the driver chose a UUID before registration" do
    @adapter.recovery_record = { locator: "planned-id" }
    @adapter.lookup_result = "planned-id"

    instance.create

    _(@adapter.events).must_equal [
      [:lookup, "planned-id", false],
      [:start, "planned-id", { locator: "planned-id", id: "planned-id" }],
    ]
  end

  it "skips boot when the confirmed ID cannot be saved" do
    @adapter.create_result = @adapter.lookup_result = "stable-id"
    @state_file.define_singleton_method(:write_atomically) do |state|
      raise Errno::EACCES, path if state.dig(:managed_vm, :current, :id)

      super(state)
    end

    error = assert_raises(Kitchen::ManagedVMFailure) { instance.create }
    _(error.message).must_include "Check permissions"
    _(@adapter.events.map(&:first)).must_equal [:create]
    _(@state_file.read.dig(:managed_vm, :current)).must_equal({ locator: "planned-vm" })
  end

  it "skips create when its recovery locator cannot be saved" do
    @state_file.write(last_action: "destroy")
    @state_file.define_singleton_method(:write_atomically) { |_state| raise Errno::EACCES, path }

    assert_raises(Kitchen::ManagedVMFailure) { instance.create }

    _(@adapter.events).must_be_empty
    _(@state_file.read).must_equal({ last_action: "destroy" })
  end

  it "preserves a failed state write over the preceding provider error" do
    target = instance
    @adapter.create_result = nil
    @adapter.expects(:lookup).raises(Kitchen::ActionFailed, "provider inventory unavailable")
    @state_file.define_singleton_method(:write_atomically) do |state|
      raise Errno::EACCES, path if state[:last_error]

      super(state)
    end

    error = _ { target.create }.must_raise Kitchen::ManagedVMFailure

    _(error.diagnostic_message).must_include "Check permissions and free space"
    _(Kitchen::FailureGuidance.code_for(error)).must_be_nil
  end

  it "preserves state repair guidance after the provider already removed the VM" do
    @adapter.create_result = @adapter.lookup_result = "stable-id"
    target = instance
    target.create
    @state_file.define_singleton_method(:write_atomically) do |state|
      raise Errno::EACCES, path if state.dig(:managed_vm, :current, :removed)

      super(state)
    end

    error = _ { target.destroy }.must_raise Kitchen::ManagedVMFailure

    _(@adapter.events).must_include [:remove, "stable-id"]
    _(error.diagnostic_message).must_include "Check permissions and free space"
    _(error.diagnostic_message).wont_include "kitchen destroy"
    _(Kitchen::FailureGuidance.code_for(error)).must_be_nil
  end

  it "reports an unsuccessful destroy if the saved state cannot be removed" do
    @adapter.create_result = @adapter.lookup_result = "stable-id"
    instance.create
    @state_file.define_singleton_method(:destroy!) { raise Errno::EACCES, path }

    error = assert_raises(Kitchen::ManagedVMFailure) { instance.destroy }

    _(error.message).must_include "could not clear saved state"
    _(error.message).must_include "kitchen destroy default-ubuntu"
    _(@state_file.read.dig(:managed_vm, :current, :removed)).must_equal true
    _(@state_file.read[:last_action]).must_equal "create"
  end

  it "leaves the owning driver's state untouched when a different driver is configured" do
    @adapter.create_result = @adapter.lookup_result = "stable-id"
    instance.create
    target = instance
    target.driver.managed_vm_adapter = nil
    @state_file.define_singleton_method(:write_atomically) { |_state| raise "unexpected state write" }

    error = assert_raises(Kitchen::ManagedVMFailure) { target.destroy }

    _(error.message).must_include "Restore the managed VM driver"
    _(@state_file.read.dig(:managed_vm, :current, :id)).must_equal "stable-id"
  end

  it "prevents login and exec after switching to a different driver" do
    @adapter.create_result = @adapter.lookup_result = "stable-id"
    instance.create
    target = instance(driver: Kitchen::Driver::Dummy.new)
    target.transport.expects(:connection).never

    error = assert_raises(Kitchen::ManagedVMFailure) { target.login }
    _(error.message).must_include "Restore the managed VM driver"
    assert_raises(Kitchen::ManagedVMFailure) { target.remote_exec("hostname") }
  end

  it "leaves the managed_vm key available to a legacy driver" do
    @state_file.write(managed_vm: true, last_action: "create")
    target = instance(driver: Kitchen::Driver::Dummy.new)

    target.create
    _(@state_file.read[:managed_vm]).must_equal true
    target.destroy
    _(File.exist?(@state_file.path)).must_equal false
  end

  it "leaves verification history alone when the guest fails preflight" do
    @adapter.create_result = @adapter.lookup_result = "stable-id"
    instance.verify
    saved = @state_file.read
    saved[:managed_vm][:current][:ready] = false
    @state_file.write(saved)
    @state_file.expects(:write_atomically).never

    assert_raises(Kitchen::ManagedVMFailure) { instance.converge }
    _(@state_file.read).must_equal saved
  end

  it "preserves a legacy managed_vm key when an adopting driver cannot use it" do
    @state_file.write(managed_vm: { legacy: "value" }, last_action: "verify")

    assert_raises(Kitchen::ManagedVMFailure) { instance.create }

    _(@state_file.read).must_equal({ managed_vm: { legacy: "value" }, last_action: "verify" })
    _(@adapter.events).must_be_empty
  end

  it "checkpoints unavailable readiness before repeating create" do
    @adapter.create_result = @adapter.lookup_result = "stable-id"
    target = instance
    target.create
    @adapter.start_error = "The guest address changed."
    target.transport.expects(:connection).never

    assert_raises(Kitchen::ManagedVMFailure) { target.create }

    _(@adapter.events.last[2][:ready]).must_equal false
    assert_raises(Kitchen::ManagedVMFailure) { target.remote_exec("hostname") }
  end

  it "invalidates the old connection before preparing a replacement" do
    @adapter.create_result = @adapter.lookup_result = "stable-id"
    target = instance
    target.create
    @adapter.lookup_result = :absent
    @adapter.prepare_error = "Cannot prepare the replacement."
    target.transport.expects(:connection).never

    assert_raises(Kitchen::ManagedVMFailure) { target.create }

    _(@state_file.read.dig(:managed_vm, :current, :ready)).must_equal false
    assert_raises(Kitchen::ManagedVMFailure) { target.remote_exec("hostname") }
  end

  it "withdraws guest readiness before a destroy with inconclusive ownership" do
    @adapter.create_result = @adapter.lookup_result = "stable-id"
    target = instance(hooks: { finally_destroy: [{ remote: "hostname" }] })
    target.create
    @adapter.lookup_result = "different-id"
    target.transport.expects(:connection).never

    error = assert_raises(Kitchen::ManagedVMFailure) { target.destroy }
    _(error.message).must_include "did not confirm which VM"
    _(@state_file.read.dig(:managed_vm, :current, :ready)).must_equal false
    assert_raises(Kitchen::ManagedVMFailure) { target.remote_exec("hostname") }
  end

  it "preserves a failed first create through a required remote finally hook" do
    @adapter.prepare_error = "Cannot prepare the VM."
    target = instance(hooks: { finally_create: [{ remote: "hostname" }] })
    target.transport.expects(:connection).never

    error = assert_raises(Kitchen::ManagedVMFailure) { target.create }
    _(error.message).must_include "Cannot prepare the VM."
    _(error.message).must_include "kitchen create default-ubuntu"
  end

  it "does not connect through a remote finally hook or status probe after deletion" do
    @adapter.create_result = @adapter.lookup_result = "stable-id"
    target = instance(hooks: { finally_destroy: [{ remote: "hostname" }] })
    target.create
    @adapter.cleanup_error = "Close the other process."
    target.transport.expects(:connection).never

    error = assert_raises(Kitchen::ManagedVMFailure) { target.destroy }
    _(error.message).must_include "Close the other process."
    _(target.status(probe: true).dig(:transport_probe, :reachable)).must_equal false
  end

  it "preserves checkpoint repair guidance when removal never reached the provider" do
    @adapter.create_result = @adapter.lookup_result = "stable-id"
    target = instance
    target.create
    @adapter.events.clear
    @state_file.expects(:write_atomically).raises(Errno::EACCES)

    error = _ { target.destroy }.must_raise Kitchen::ManagedVMFailure

    _(error.message).must_include "Check permissions and free space"
    _(Kitchen::FailureGuidance.code_for(error)).must_be_nil
    _(@adapter.events).must_be_empty
  end

  it "resumes cleanup after a required remote pre-destroy hook ran before removal" do
    @adapter.create_result = @adapter.lookup_result = "stable-id"
    target = instance(hooks: { pre_destroy: [{ remote: "hostname" }] })
    target.create
    connection = mock("guest connection")
    target.transport.expects(:connection).once.returns(connection)
    connection.expects(:execute).with("hostname").once
    @adapter.cleanup_error = "Close the other process."

    error = assert_raises(Kitchen::ManagedVMFailure) { target.destroy }
    assert_includes error.message, "Close the other process."

    @adapter.cleanup_error = nil
    target.destroy

    removals = @adapter.events.select { |event| event.first == :remove }
    assert_equal [[:remove, "stable-id"]], removals
    refute File.exist?(@state_file.path)
  end

  it "allows teardown after initial boot failed without saving a last action" do
    @adapter.create_result = @adapter.lookup_result = "stable-id"
    target = instance(hooks: { pre_destroy: [{ remote: "hostname" }] })
    @adapter.start_error = "The guest never booted."
    target.transport.expects(:connection).never

    assert_raises(Kitchen::ManagedVMFailure) { target.create }
    assert_nil @state_file.read[:last_action]

    target.destroy

    assert_includes @adapter.events, [:remove, "stable-id"]
    refute File.exist?(@state_file.path)
  end

  it "checks guest readiness after VM removal without requiring destroy before another create" do
    @adapter.create_result = @adapter.lookup_result = "stable-id"
    instance.converge
    @adapter.cleanup_error = "Close the other process."
    assert_raises(Kitchen::ManagedVMFailure) { instance.destroy }

    error = assert_raises(Kitchen::ManagedVMFailure) { instance.converge }
    _(error.message).must_include "kitchen create default-ubuntu"
    assert_raises(Kitchen::ManagedVMFailure) { instance.remote_exec("hostname") }
    _(@state_file.read[:last_action]).must_equal "converge"

    @adapter.locator = "replacement-name"
    @adapter.create_result = @adapter.lookup_result = "replacement-id"
    instance.create
    instance.converge
    _(@state_file.read[:last_action]).must_equal "converge"
  end

  it "reports actionable terminal output for a failed destroy without a trace at debug level" do
    @adapter.create_result = @adapter.lookup_result = "stable-id"
    target = instance
    target.create
    @adapter.lookup_result = nil
    runner = Object.new
    runner.extend(Kitchen::Command::RunAction)
    runner.define_singleton_method(:options) { {} }
    previous_logger = Kitchen.logger

    out, err = capture_io do
      Kitchen.logger = Kitchen::Logger.new(level: :debug, stdout: $stdout)
      assert_raises(SystemExit) do
        Kitchen.with_friendly_errors { runner.run_action(:destroy, [target]) }
      end
    end

    _(err).must_include "Kitchen could not destroy default-ubuntu."
    _(err).must_include "Check the VM in the hypervisor."
    _(err).must_include "kitchen destroy default-ubuntu"
    _("#{out}#{err}").wont_match(/backtrace|\.rb:\d+/i)
  ensure
    Kitchen.logger = previous_logger
  end

  it "holds the driver lock from the first state read" do
    target = instance
    @adapter.lookup_result = @adapter.create_result = "stable-id"
    attempts = []
    lock_path = target.driver.lock_path
    @state_file.define_singleton_method(:read) do
      File.open(lock_path, File::RDWR | File::CREAT, 0o600) do |other|
        attempts << other.flock(File::LOCK_EX | File::LOCK_NB)
      end
      super()
    end

    target.create
    _(attempts).wont_be_empty
    _(attempts.uniq).must_equal [false]
    File.open(target.driver.lock_path, "r+") do |other|
      _(other.flock(File::LOCK_EX | File::LOCK_NB)).must_equal 0
    end
  end
end
