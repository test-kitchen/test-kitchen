# SPDX-License-Identifier: Apache-2.0

require "timeout" unless defined?(Timeout)
require_relative "managed_vm_lifecycle"
require_relative "state_file"

module Kitchen
  # Live doctor checks use the currently saved instance and never repair it.
  # @api private
  class DoctorChecks
    DEADLINE = 5

    def initialize(instance, state_file)
      @instance = instance
      @state_file = state_file
    end

    def call
      state = @state_file.read
      if block_given?
        plugin_problem = yield(state)
        return changed_state if state != @state_file.read
      end
      vm, guest = managed_vm(state)
      ssh = guest ? transport(state) : [:skipped, "the guest is not ready"]
      return changed_state if state != @state_file.read

      [report("Managed VM", vm), report("Transport", ssh)].include?(:failed) || !!plugin_problem
    rescue StateFileLoadError, SystemCallError, IOError
      @instance.error("Live checks failed: could not read saved instance state.")
      true
    end

    private

    def changed_state
      @instance.warn("Live checks inconclusive: saved instance state changed during diagnosis. Run doctor again.")
      true
    end

    def managed_vm(state)
      records = ManagedVMLifecycle.records(state)
      if state.key?(:managed_vm) && !records
        return [[:failed, "saved VM state is unsupported"], false]
      end
      return [[:skipped, "no managed VM record"], !state[:last_action].nil?] unless records

      driver = @instance.driver
      unless records[:driver] == driver.class.name
        return [[:failed, "the configured driver does not own the saved VM"], false]
      end

      current = records[:current]
      retired = records[:cleanup]
      unless retired.is_a?(Array) && (current.nil? || valid_record?(current)) && retired.all? { |record| valid_record?(record) }
        return [[:failed, "saved VM state is unsupported"], false]
      end

      pending_cleanup = !retired.empty?
      if current&.fetch(:removed, false)
        return [[:failed, "VM removal was recorded. Associated resources still need cleanup."], false]
      end

      unless current
        summary = pending_cleanup ? [:failed, "retired VM resources are pending cleanup"] : [:skipped, "no VM is recorded"]
        return [summary, false]
      end

      result = within_deadline("the provider did not confirm the recorded VM") do
        adapter = driver.managed_vm_adapter if driver.respond_to?(:managed_vm_adapter)
        next [:skipped, "no supported provider check"] unless adapter

        id = current[:id]
        reference = id || current.fetch(:locator)
        observed = adapter.lookup(reference, confirmed: !id.nil?, record: current, timeout: DEADLINE)
        check_vm(observed, id, current[:ready], pending_cleanup)
      end
      [result, result.first == :passed || result.first == :cleanup]
    end

    def valid_record?(record)
      return false unless record.is_a?(Hash)

      %i{ready removed}.all? { |key| !record.key?(key) || [true, false].include?(record[key]) } &&
        (!record.key?(:id) || (record[:id].is_a?(String) && !record[:id].empty?)) &&
        (record[:id] || record[:locator])
    end

    def check_vm(observed, id, ready, pending_cleanup)
      return [:failed, "the recorded VM is absent"] if observed == :absent
      unless observed.is_a?(String) && !observed.empty? && (!id || id == observed)
        return [:failed, "the provider did not confirm the recorded VM"]
      end
      return [:failed, "the provider found a VM. The saved guest is not ready."] unless id && ready
      return [:cleanup, "the VM is confirmed. Retired VM resources still need cleanup."] if pending_cleanup

      [:passed, "the provider confirmed the recorded VM"]
    end

    def transport(state)
      transport = @instance.transport
      return [:skipped, "no supported live check"] unless transport.respond_to?(:doctor_connection)
      return [:skipped, "saved instance state changed"] if state != @state_file.read

      within_deadline("could not establish the configured connection") do
        result = transport.doctor_connection(state, timeout: DEADLINE)
        case result
        when :passed then [:passed, "authenticated successfully"]
        when :skipped then [:skipped, "no guest endpoint"]
        else [:failed, "could not establish the configured connection"]
        end
      end
    end

    def within_deadline(failure, &block)
      Timeout.timeout(DEADLINE, &block)
    rescue Timeout::Error
      [:failed, "check timed out"]
    rescue ::StandardError
      [:failed, failure]
    end

    def report(label, result)
      status, detail = result
      status = :failed if status == :cleanup
      message = "#{label} check #{status}: #{detail.delete_suffix(".")}."
      status == :failed ? @instance.error(message) : @instance.info(message)
      status
    end
  end
end
