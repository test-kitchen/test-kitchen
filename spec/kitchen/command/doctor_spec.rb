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

require_relative "../../spec_helper"

require "kitchen"
require "kitchen/collection"
require "kitchen/command/doctor"

describe Kitchen::Command::Doctor do
  let(:healthy) { stub(name: "healthy", doctor_action: false) }
  let(:shell)   { stub }

  def doctor(instances, options = {})
    command = Kitchen::Command::Doctor.new(
      ["all"],
      { all: true }.merge(options),
      action: "doctor",
      help: -> {},
      config: stub(instances: Kitchen::Collection.new(instances)),
      shell:
    )
    capture_io { command.call }
  end

  it "uses the exact target and reports a failing live diagnosis" do
    named_all = mock("literal all")
    named_all.stubs(:name).returns("all")
    named_all.expects(:doctor_action).never
    named_all.expects(:doctor_live_action).returns(true)
    error = _ { doctor([healthy, named_all], exact: true) }.must_raise SystemExit
    _(error.status).must_equal 1
  end

  it "does not fall back to matching another instance" do
    another = mock("similar instance")
    another.stubs(:name).returns("all-extra")
    _(proc { doctor([another], exact: true) }).must_raise Kitchen::UserError
  end

  it "rejects duplicate exact instance names without contacting either instance" do
    targets = Array.new(2) { mock("ambiguous").tap { |target| target.stubs(:name).returns("all") } }
    targets.each { |target| target.expects(:doctor_live_action).never }

    error = _ { doctor(targets, exact: true) }.must_raise Kitchen::UserError

    _(error.message).must_include "Multiple instances"
  end

  it "doctors the remaining instances after one reports a problem" do
    sick = stub(name: "sick", doctor_action: true)
    later = mock("later")
    later.stubs(:name).returns("later")
    later.expects(:doctor_action).returns(false)

    _ { doctor([sick, later]) }.must_raise SystemExit
  end

  it "exits non-zero when an instance reports a problem" do
    sick = stub(name: "sick", doctor_action: true)

    error = _ { doctor([healthy, sick]) }.must_raise SystemExit

    _(error.status).must_equal 1
  end

  it "does not exit when no instance reports a problem" do
    doctor([healthy])
  end
  it "keeps a failed check's exit status while redacting its diagnostic" do
    console = StringIO.new
    Kitchen.stubs(:logger).returns(Kitchen::Logger.new(stdout: console))
    sick = stub(name: "sick")
    sick.define_singleton_method(:doctor_action) do
      Kitchen.logger.error("cannot reach host: authorization: bearer doctor.credential!/+==")
      true
    end

    error = _ { doctor([sick]) }.must_raise SystemExit

    _(error.status).must_equal 1
    _(console.string).must_include "cannot reach host: authorization: bearer ******"
    _(console.string).wont_include "doctor.credential"
  end

end
