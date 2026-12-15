# SPDX-License-Identifier: Apache-2.0

require_relative "../spec_helper"
require "kitchen/doctor_checks"

describe Kitchen::DoctorChecks do
  let(:driver) { mock("driver") }
  let(:transport) { mock("transport") }
  let(:state_file) { mock("state file") }
  let(:instance) { stub(driver:, transport:, info: nil, error: nil, warn: nil) }
  let(:checks) { Kitchen::DoctorChecks.new(instance, state_file) }
  let(:record) { { id: "vm-1", ready: true } }
  let(:state) do
    {
      last_action: "create",
      managed_vm: { schema: Kitchen::ManagedVMLifecycle::STATE_SCHEMA, current: record,
                    driver: driver.class.name, cleanup: [] },
    }
  end

  it "checks the confirmed provider target before attempting authentication" do
    state_file.stubs(:read).returns(state)
    adapter = mock("adapter")
    driver.expects(:managed_vm_adapter).returns(adapter)
    adapter.expects(:lookup).with("vm-1", confirmed: true, record:, timeout: 5).returns("vm-1")
    transport.expects(:doctor_connection).with(state, timeout: 5).returns(:passed)
    _(checks.call).must_equal false
  end

  it "skips guest authentication after VM removal and reports pending cleanup" do
    record[:removed] = true
    state_file.stubs(:read).returns(state)
    driver.expects(:managed_vm_adapter).never
    transport.expects(:doctor_connection).never
    instance.expects(:error).with(regexp_matches(/Associated resources still need cleanup/))
    _(checks.call).must_equal true
  end

  it "does not contact the guest if saved state was replaced after lookup" do
    replacement = { last_action: "create", instance_session_id: "new-session" }
    state_file.stubs(:read).returns(state, replacement, replacement)
    adapter = mock("adapter")
    driver.expects(:managed_vm_adapter).returns(adapter)
    adapter.expects(:lookup).returns("vm-1")
    transport.expects(:doctor_connection).never
    instance.expects(:warn).with(regexp_matches(/state changed/))
    _(checks.call).must_equal true
  end

  it "invalidates checks if state is replaced during a plugin check" do
    replacement = { last_action: "create", instance_session_id: "new-session" }
    state_file.expects(:read).twice.returns(state, replacement)
    driver.expects(:managed_vm_adapter).never
    transport.expects(:doctor_connection).never
    instance.expects(:warn).with(regexp_matches(/state changed/))

    _(checks.call { |snapshot| _(snapshot).must_equal state }).must_equal true
  end

  it "reports a malformed state file without leaking its contents" do
    state_file.expects(:read).raises(Kitchen::StateFileLoadError, "password=private")
    instance.expects(:error).with("Live checks failed: could not read saved instance state.")
    driver.expects(:managed_vm_adapter).never

    _(checks.call).must_equal true
  end

  it "rejects malformed records before looking up the VM" do
    state_file.stubs(:read).returns(state)
    driver.expects(:managed_vm_adapter).never
    transport.expects(:doctor_connection).never
    [42, { id: "vm-1", ready: "false" }, { id: "vm-1", removed: "false" }].each do |current|
      state[:managed_vm][:current] = current
      _(checks.call).must_equal true
    end
  end

  it "does not consult a replacement driver about the saved VM" do
    state[:managed_vm][:driver] = "FormerDriver"
    state_file.stubs(:read).returns(state)
    driver.expects(:managed_vm_adapter).never
    transport.expects(:doctor_connection).never
    _(checks.call).must_equal true
  end

  it "does not expose provider error details" do
    state_file.stubs(:read).returns(state)
    adapter = mock("adapter")
    driver.expects(:managed_vm_adapter).returns(adapter)
    adapter.expects(:lookup).raises(RuntimeError, "password=private")
    transport.expects(:doctor_connection).never
    instance.expects(:error).with("Managed VM check failed: the provider did not confirm the recorded VM.")
    _(checks.call).must_equal true
  end
end
