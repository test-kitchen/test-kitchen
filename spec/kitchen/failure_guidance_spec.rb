# SPDX-License-Identifier: Apache-2.0

require_relative "../spec_helper"
require "kitchen/transport/base"
require "kitchen/failure_guidance"

describe Kitchen::FailureGuidance do
  let(:run_id) { "c3761178-3590-4cd5-8fe2-ebb8fdb4d55d" }
  let(:action_id) { "718b0134-4edd-4f37-900a-8523178d218a" }

  it "generates only an exact diagnostic for a shell-safe instance name" do
    _(Kitchen::FailureGuidance.command("default-ubuntu")).must_equal "kitchen doctor --exact -- default-ubuntu"
    _(Kitchen::FailureGuidance.command("vm; destroy all")).must_be_nil
    _(Kitchen::FailureGuidance.command("vm\nsecret")).must_be_nil
  end

  it "requires the recorded run, action and instance to match" do
    event = {
      "event_type" => "log", "level" => "error", "failure_guidance" => "ssh_connection",
      "message" => "Converge failed on instance <default-ubuntu>.",
      "kitchen_run_id" => run_id, "action_id" => action_id,
      "instance" => "default-ubuntu", "action" => "converge"
    }
    guidance = Kitchen::FailureGuidance.from_event(event, instance: "default-ubuntu", run_id:, action_id:)
    _(guidance).must_equal "ssh_connection"
    _(Kitchen::FailureGuidance.from_event(event, instance: "other", run_id:, action_id:)).must_be_nil
    _(Kitchen::FailureGuidance.from_event(event, instance: "default-ubuntu", run_id:, action_id: run_id)).must_be_nil
    _(Kitchen::FailureGuidance.from_event(event, instance: "default-ubuntu", run_id: action_id, action_id:)).must_be_nil
    event["failure_guidance"] = "secret from the provider"
    _(Kitchen::FailureGuidance.from_event(event, instance: "default-ubuntu", run_id:, action_id:)).must_be_nil
  end

  it "preserves exception classes and identifies a marked cause through wrappers" do
    cause = Kitchen::Transport::TransportFailed.new("secret")
    wrapper = Kitchen::ActionFailed.new("wrapped", cause)
    _(Kitchen::FailureGuidance.code_for(wrapper)).must_be_nil
    Kitchen::FailureGuidance.mark(cause, "ssh_connection")
    _(Kitchen::FailureGuidance.code_for(wrapper)).must_equal "ssh_connection"
    _(cause.class).must_equal Kitchen::Transport::TransportFailed
  end
end
