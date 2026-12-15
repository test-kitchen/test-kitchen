#
# Author:: Fletcher Nichol (<fnichol@nichol.ca>)
#
# Copyright (C) 2013, Fletcher Nichol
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

require "kitchen"
require "kitchen/command"

class RunActionDummy
  include Kitchen::Command::RunAction

  attr_reader :options
  attr_accessor :config

  def initialize(options = {})
    @options = options
  end
end

class RunActionInstance
  attr_reader :name

  def initialize(name, failure = nil)
    @name = name
    @failure = failure
    @cleaned = false
    @created = false
  end

  def create(*)
    @created = true
    raise @failure if @failure
  end

  def created?
    @created
  end

  def cleaned?
    @cleaned
  end

  def cleanup!
    @cleaned = true
  end
end

describe Kitchen::Command::RunAction do
  let(:runner) { RunActionDummy.new(concurrency: 2) }

  it "records failures from concurrent actions" do
    instances = [
      RunActionInstance.new("one", Kitchen::ActionFailed.new("first")),
      RunActionInstance.new("two", Kitchen::ActionFailed.new("second")),
    ]

    error = _ { runner.run_action(:create, instances) }
      .must_raise Kitchen::ActionFailed

    _(error.message).must_include "2 actions failed."
    _(error.message).must_include "first on one"
    _(error.message).must_include "second on two"
  end

  it "cleans up instances after action failures" do
    instance = RunActionInstance.new("one", Kitchen::ActionFailed.new("first"))

    _ { runner.run_action(:create, [instance]) }
      .must_raise Kitchen::ActionFailed

    _(instance.cleaned?).must_equal true
  end

  it "emits exact diagnostics for each classified failure only when requested" do
    instances = %w{one two}.map do |name|
      failure = Kitchen::ManagedVMFailure.new("original failure for #{name}")
      RunActionInstance.new(name, Kitchen::FailureGuidance.mark(failure, "vm_lookup"))
    end
    statuses = [false, true].map do |enabled|
      output, errors = capture_io do
        command = RunActionDummy.new(concurrency: 2, failure_guidance: enabled)
        command.config = stub(instances:)
        exit_error = _ { Kitchen.with_friendly_errors { command.run_action(:create, instances) } }.must_raise SystemExit
        _(exit_error.status).must_equal 20
      end
      [output, errors]
    end
    _(statuses.first.last).must_include "original failure for one"
    %w{one two}.each do |name|
      command = "kitchen doctor --exact -- #{name}"
      _(statuses.first.last).wont_include command
      _(statuses.last.last).must_include command
    end
  end

  it "preserves the repair detail and omits a mutating retry in enhanced output" do
    failure = Kitchen::ManagedVMLifecycle.failure(:destroy, "one",
      Kitchen::ManagedVMLifecycle::StateUnchanged.new("Check permissions and free space."))
    instance = RunActionInstance.new("one", failure)
    command = RunActionDummy.new(failure_guidance: true)
    command.config = stub(instances: [instance, RunActionInstance.new("one")])

    _, errors = capture_io do
      _ { Kitchen.with_friendly_errors { command.run_action(:create, [instance]) } }.must_raise SystemExit
    end

    _(errors).must_include "Check permissions and free space"
    _(errors).wont_include "kitchen destroy"
    _(errors).wont_include "kitchen doctor"
  end

  it "runs the action when concurrency is zero" do
    instance = RunActionInstance.new("one")

    RunActionDummy.new(concurrency: 0).run_action(:create, [instance])

    _(instance.created?).must_equal true
  end

  it "runs the action when concurrency is negative" do
    instance = RunActionInstance.new("one")

    RunActionDummy.new(concurrency: -4).run_action(:create, [instance])

    _(instance.created?).must_equal true
  end

  it "runs every instance when concurrency exceeds the instance count" do
    instances = [RunActionInstance.new("one"), RunActionInstance.new("two")]

    RunActionDummy.new(concurrency: 9).run_action(:create, instances)

    _(instances.map(&:created?)).must_equal [true, true]
  end

  it "restores Thread.abort_on_exception after fail fast runs" do
    original = Thread.abort_on_exception
    Thread.abort_on_exception = false
    instance = RunActionInstance.new("one")

    RunActionDummy.new(concurrency: 1, fail_fast: true)
      .run_action(:create, [instance])

    _(Thread.abort_on_exception).must_equal false
  ensure
    Thread.abort_on_exception = original
  end
end
