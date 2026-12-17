require_relative "errors"
require_relative "failure_guidance"

module Kitchen
  # Coordinates managed VM operations supplied by an opted-in driver.
  # @api private
  class ManagedVMLifecycle
    LOOKUP_TIMEOUT = 30
    LOOKUP_INTERVAL = 1
    STATE_SCHEMA = "kitchen.managed_vm.v1".freeze

    class StateUnchanged < ActionFailed
      attr_reader :diagnostic_message

      def initialize(message, diagnostic_message: message)
        super(message)
        @diagnostic_message = diagnostic_message
        FailureGuidance.stop(self)
      end
    end

    def self.records(state)
      records = state[:managed_vm]
      records if records.is_a?(Hash) && records[:schema] == STATE_SCHEMA
    end

    def self.validate_owner!(state, driver_name)
      records = records(state)
      return unless records
      return if driver_name && driver_name == records[:driver]

      raise StateUnchanged, "Restore the managed VM driver (#{records[:driver]}) in the Kitchen configuration."
    end

    def self.validate_record_key!(state)
      return if !state.key?(:managed_vm) || records(state)

      raise StateUnchanged, "Saved state already uses the managed_vm key. Use the previous driver version to clean up the instance before opting in."
    end

    def self.validate_guest!(state, instance_name)
      records = records(state)
      return if !records || records.dig(:current, :ready)

      detail = "The VM has no confirmed guest connection."
      raise StateUnchanged.new("#{detail} Run `kitchen create #{instance_name}` to reconnect.", diagnostic_message: detail)
    end

    def self.failure_message(action, instance_name, problem)
      "Kitchen could not #{action} #{instance_name}. #{problem} Then retry `kitchen #{action} #{instance_name}`."
    end

    def self.failure(action, instance_name, problem, state_write_failed: false)
      error = ManagedVMFailure.new(failure_message(action, instance_name, problem))
      detail = problem.is_a?(StateUnchanged) ? problem.diagnostic_message : problem.to_s
      error.diagnostic_message = "Kitchen could not #{action} #{instance_name}. #{detail}"
      FailureGuidance.stop(error) if state_write_failed || problem.is_a?(StateUnchanged)
      error
    end

    def initialize(adapter, state_file, driver_name, instance_name)
      @adapter = adapter
      @state_file = state_file
      @driver_name = driver_name
      @instance_name = instance_name
    end

    def create(state)
      records = load_records(state)
      record = records[:current]
      if record && record[:ready]
        record[:ready] = false
        checkpoint(state)
      end
      result = record[:removed] ? :absent : lookup(record) if record

      if record.nil? || record[:removed] || (record[:id] && result == :absent)
        locator = @adapter.prepare(state)
        raise ClientError, "A managed VM driver must supply a recovery locator." if locator.nil?

        records[:cleanup] << record if record
        record = records[:current] = { locator: }
        checkpoint(state)
        result = :absent
      end

      if result == :absent || (result == :replay && !record[:id])
        id = @adapter.create(record) { checkpoint(state) }
        confirm(record, require_vm(id, record, :create), state) if id
        result = lookup(record)
      end

      id = require_vm(result, record, :create)
      confirm(record, id, state)
      @adapter.start(id, record, state) { checkpoint(state) }
      record[:ready] = true
    end

    def destroy(state)
      records = load_records(state)
      if (record = records[:current])
        remove(record, state) unless record[:removed]
        cleanup(record, state)
      end
      records.fetch(:cleanup).each { |retired| cleanup(retired, state) }
    end

    private

    def cleanup(record, state)
      @adapter.cleanup(record) { checkpoint(state) }
    rescue ActionFailed => e
      FailureGuidance.mark(e, "vm_cleanup") unless e.is_a?(StateUnchanged)
      raise
    end

    def remove(record, state)
      if record[:ready]
        record[:ready] = false
        checkpoint(state)
      end
      result = lookup(record)
      unless result == :absent
        id = require_vm(result, record, :destroy)
        record[:ready] = false
        record[:id] = id
        checkpoint(state)
        confirm_removal(id, record, state)
      end
      record[:ready] = false
      record[:removed] = true
      checkpoint(state)
    end

    def confirm_removal(id, record, state)
      removed = @adapter.remove(id, record) { checkpoint(state) }
      return if removed == :absent || lookup(record, deleting: true) == :absent

      raise ActionFailed, "The hypervisor did not confirm that the VM was deleted. Check the VM in the hypervisor."
    rescue ActionFailed => e
      FailureGuidance.mark(e, "vm_removal") unless e.is_a?(StateUnchanged) || FailureGuidance.code_for(e)
      raise
    end

    def load_records(state)
      records = self.class.records(state)
      return records if records

      self.class.validate_record_key!(state)

      record = @adapter.recover(state)
      state[:managed_vm] = { schema: STATE_SCHEMA, driver: @driver_name, current: record, cleanup: [] }
      checkpoint(state) if record
      state.fetch(:managed_vm)
    end

    def lookup(record, deleting: false)
      deadline = monotonic_time + LOOKUP_TIMEOUT
      reference = record[:id] || record.fetch(:locator)
      reason = nil
      loop do
        remaining = deadline - monotonic_time
        if remaining <= 0
          message = "Timed out waiting for the provider to confirm the VM status. Check the VM in the provider."
          raise ActionFailed, [message, reason].compact.join(" ")
        end

        result = @adapter.lookup(reference, confirmed: !!record[:id], record:, timeout: remaining)
        uncertain = result == :uncertain || (result.is_a?(Array) && result.first == :uncertain)
        still_present = deleting && result == record[:id]
        return result unless uncertain || still_present

        reason = result[1] if result.is_a?(Array) && result[1]
        remaining = deadline - monotonic_time
        sleep([remaining, LOOKUP_INTERVAL].min) if remaining > 0
      end
    rescue ActionFailed => e
      FailureGuidance.mark(e, "vm_lookup")
      raise
    end

    def monotonic_time
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def require_vm(result, record, action)
      if result.is_a?(String) && !result.empty? && (!record[:id] || record[:id] == result)
        return result
      end

      problem = if action == :create && result == :absent
                  "The hypervisor did not register the VM."
                else
                  "The hypervisor did not confirm which VM belongs to this instance."
                end
      raise FailureGuidance.mark(ActionFailed.new("#{problem} Check the VM in the hypervisor."), "vm_lookup")
    end

    def confirm(record, id, state)
      return if record[:id] == id

      record[:id] = id
      checkpoint(state)
    end

    def checkpoint(state)
      @state_file.write_atomically(state)
    rescue SystemCallError, IOError => e
      raise StateUnchanged, "Could not save VM progress for #{@instance_name}. " \
        "Check permissions and free space for #{@state_file.path}. (#{e.message})"
    end
  end
end
