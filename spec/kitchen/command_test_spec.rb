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
require "kitchen/command/test"
require "kitchen/collection"

describe Kitchen::Command::Test do
  let(:command) do
    Kitchen::Command::Test.new([], { destroy: "sometimes" }, shell: mock("shell"))
  end

  it "raises UserError for an invalid destroy mode" do
    error = _ { command.call }.must_raise Kitchen::UserError

    _(error.message).must_equal "Destroy mode must be passing, always, or never."
  end

  describe "an exact instance selector" do
    let(:instance_name) { "tls[*]-local" }
    let(:selected) { stub(name: instance_name, cleanup!: nil) }
    let(:other) { stub(name: "\\A#{Regexp.escape(instance_name)}\\z", cleanup!: nil) }
    let(:instances) { Kitchen::Collection.new([other, selected]) }

    def exact_command(*names)
      Kitchen::Command::Test.new(names, { destroy: "passing", exact: true },
        config: stub(instances: instances), shell: mock("shell"))
    end

    it "tests the selected instance when another name equals its anchored selector" do
      selected.expects(:test).with(:passing)
      other.expects(:test).never

      exact_command(instance_name).call
    end

    it "fails if the requested name is absent even when it matches as a regex" do
      selected.expects(:test).never
      other.expects(:test).never

      error = assert_raises(Kitchen::UserError) { exact_command(".*").call }

      assert_includes error.message, "No instance named"
    end

    it "validates all names before running any instance" do
      selected.expects(:test).never
      other.expects(:test).never

      assert_raises(Kitchen::UserError) { exact_command(instance_name, "missing").call }
    end

    it "tests multiple exact names once each" do
      selected.expects(:test).with(:passing).once
      other.expects(:test).with(:passing).once

      exact_command(instance_name, other.name, instance_name).call
    end
  end
end
