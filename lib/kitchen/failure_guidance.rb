# SPDX-License-Identifier: Apache-2.0

module Kitchen
  # Controlled guidance shared by the CLI and saved failure briefs.
  # @api private
  module FailureGuidance
    SUMMARIES = {
      "vm_lookup" => "The provider could not confirm the VM status. Check the provider before retrying.",
      "vm_removal" => "VM removal was not confirmed. Check the VM and its associated resources.",
      "vm_cleanup" => "Cleanup could not finish. Resources associated with a removed VM may still need attention.",
      "ssh_connection" => "Kitchen could not establish an SSH session. Check transport connectivity and authentication.",
    }.freeze
    UUID = /\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/
    PHASES = %w{create setup converge verify destroy}.freeze

    def self.command(instance)
      return unless instance.is_a?(String) && instance.match?(/\A[a-zA-Z0-9_][a-zA-Z0-9_.-]*\z/)

      "kitchen doctor --exact -- #{instance}"
    end

    def self.mark(error, code)
      error.instance_variable_set(:@kitchen_failure_guidance, code)
      error
    end

    def self.stop(error)
      mark(error, :stop)
    end

    def self.code_for(error)
      seen = {}.compare_by_identity
      while error.is_a?(Exception) && !seen[error]
        seen[error] = true
        code = error.instance_variable_get(:@kitchen_failure_guidance)
        return if code == :stop
        return code if SUMMARIES.key?(code)

        original = error.original if error.respond_to?(:original)
        error = original.is_a?(Exception) && !seen[original] ? original : error.cause
        original = nil
      end
      nil
    end

    def self.from_event(event, instance:, run_id:, action_id:)
      return unless [run_id, action_id].all? { |id| id.is_a?(String) && UUID.match?(id) }
      return unless event["event_type"] == "log" && %w{error fatal}.include?(event["level"])
      return unless event.values_at("instance", "kitchen_run_id", "action_id") == [instance, run_id, action_id]
      return unless PHASES.include?(event["action"])

      return unless event["message"] == "#{event["action"].capitalize} failed on instance <#{instance}>."

      code = event["failure_guidance"]
      code if SUMMARIES.key?(code)
    end
  end
end
