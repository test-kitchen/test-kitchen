#
# Author:: Fletcher Nichol (<fnichol@nichol.ca>)
#
# Copyright (C) 2012, 2013, 2014, Fletcher Nichol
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

require "benchmark" unless defined?(Benchmark)
require "fileutils" unless defined?(FileUtils)
require "securerandom" unless defined?(SecureRandom)
require "time" unless defined?(Time.zone_offset)

require_relative "instance_matrix"
require_relative "logging"
require_relative "managed_vm_lifecycle"
require_relative "doctor_checks"

module Kitchen
  # An instance of a suite running on a platform. A created instance may be a
  # local virtual machine, cloud instance, container, or even a bare metal
  # server, which is determined by the platform's driver.
  #
  # @author Fletcher Nichol <fnichol@nichol.ca>
  class Instance
    include Logging

    class << self
      # @return [Hash] a hash of mutexes, arranged by Plugin class names
      # @api private
      attr_accessor :mutexes

      # Generates a name for an instance given a suite and platform.
      #
      # @param suite [Suite,#name] a Suite
      # @param platform [Platform,#name] a Platform
      # @return [String] a normalized, consistent name for an instance
      def name_for(suite, platform)
        InstanceMatrix.name_for(suite, platform)
      end
    end

    # @return [Suite] the test suite configuration
    attr_reader :suite

    # @return [Platform] the target platform configuration
    attr_reader :platform

    # @return [String] name of this instance
    attr_reader :name

    # @return [Driver::Base] driver object which will manage this instance's
    #   lifecycle actions
    attr_accessor :driver

    # @return [LifecycleHooks] lifecycle hooks manager object
    attr_accessor :lifecycle_hooks

    # @return [Provisioner::Base] provisioner object which will provide the setup
    #   and invocation instructions for configuration management and other
    #   automation tools
    attr_accessor :provisioner

    # @return [Transport::Base] transport object which will communicate with
    #   an instance.
    attr_accessor :transport

    # @return [Verifier] verifier object for instance to manage the verifier
    #   installation on this instance
    attr_accessor :verifier

    # @return [Logger] the logger for this instance
    attr_reader :logger

    # Creates a new instance, given a suite and a platform.
    #
    # @param [Hash] options configuration for a new suite
    # @option options [Suite] :suite the suite (**Required**)
    # @option options [Platform] :platform the platform (**Required**)
    # @option options [Driver::Base] :driver the driver (**Required**)
    # @option options [Provisioner::Base] :provisioner the provisioner
    #   (**Required**)
    # @option options [Transport::Base] :transport the transport
    #   (**Required**)
    # @option options [Verifier] :verifier the verifier (**Required**)
    # @option options [Logger] :logger the instance logger
    #   (default: Kitchen.logger)
    # @option options [StateFile] :state_file the state file object to use
    #   when tracking instance  state (**Required**)
    # @raise [ClientError] if one or more required options are omitted
    def initialize(options = {})
      validate_options(options)

      @suite           = options.fetch(:suite)
      @platform        = options.fetch(:platform)
      @name            = self.class.name_for(@suite, @platform)
      @driver          = options.fetch(:driver)
      @lifecycle_hooks = options.fetch(:lifecycle_hooks)
      @provisioner     = options.fetch(:provisioner)
      @transport       = options.fetch(:transport)
      @verifier        = options.fetch(:verifier)
      @logger          = options.fetch(:logger) { Kitchen.logger }
      @state_file      = options.fetch(:state_file)

      setup_driver
      setup_provisioner
      setup_transport
      setup_verifier
      setup_lifecycle_hooks
    end

    # Returns a displayable representation of the instance.
    #
    # @return [String] an instance display string
    def to_str
      "<#{name}>"
    end

    # Creates this instance.
    #
    # @see Driver::Base#create
    # @return [self] this instance, used to chain actions
    #
    # @todo rescue Driver::ActionFailed and return some kind of null object
    #   to gracefully stop action chaining
    def create
      state_file.with_publication_lock { transition_to(:create) }
    end

    # Converges this running instance.
    #
    # @see Provisioner::Base#call
    # @return [self] this instance, used to chain actions
    #
    # @todo rescue Driver::ActionFailed and return some kind of null object
    #   to gracefully stop action chaining
    def converge
      state_file.with_publication_lock { transition_to(:converge) }
    end

    # Sets up this converged instance for suite tests.
    #
    # @see Driver::Base#setup
    # @return [self] this instance, used to chain actions
    #
    # @todo rescue Driver::ActionFailed and return some kind of null object
    #   to gracefully stop action chaining
    def setup
      state_file.with_publication_lock { transition_to(:setup) }
    end

    # Verifies this set up instance by executing suite tests.
    #
    # @see Driver::Base#verify
    # @return [self] this instance, used to chain actions
    #
    # @todo rescue Driver::ActionFailed and return some kind of null object
    #   to gracefully stop action chaining
    def verify
      state_file.with_publication_lock { transition_to(:verify) }
    end

    # Destroys this instance.
    #
    # @see Driver::Base#destroy
    # @return [self] this instance, used to chain actions
    #
    # @todo rescue Driver::ActionFailed and return some kind of null object
    #   to gracefully stop action chaining
    def destroy
      state_file.with_publication_lock { transition_to(:destroy) }
    end

    # Tests this instance by creating, converging and verifying. If this
    # instance is running, it will be pre-emptively destroyed to ensure a
    # clean slate. The instance will be left post-verify in a running state.
    #
    # @param destroy_mode [Symbol] strategy used to cleanup after instance
    #   has finished verifying (default: `:passing`)
    # @return [self] this instance, used to chain actions
    #
    # @todo rescue Driver::ActionFailed and return some kind of null object
    #   to gracefully stop action chaining
    def test(destroy_mode = :passing)
      state_file.with_publication_lock { test_cycle(destroy_mode) }
    end

    def test_cycle(destroy_mode)
      begin
        elapsed = Benchmark.measure do
          banner "Cleaning up any prior instances of #{to_str}"
          transition_to(:destroy)
          logger.with_metadata(test_outcome: "running") { banner "Testing #{to_str}" }
          transition_to(:verify)
          transition_to(:destroy) if destroy_mode == :passing
        end
        info "Finished testing #{to_str} #{Util.duration(elapsed.real)}."
      ensure
        transition_to(:destroy) if destroy_mode == :always
      end
      record_test_outcome("passed", :info, "Test passed on instance #{to_str}.")
      self
    rescue ::StandardError => e
      record_test_outcome("failed", :error, e.message)
      raise
    end

    private :test_cycle

    # Runs a clean test cycle, publishes the artifact, and removes the source
    # instance after successful publication.
    #
    # @return [self] this instance, used to chain actions
    def build
      ensure_publish_supported!
      state_file.with_publication_lock do
        test_cycle(:never)
        state = guest_state(:publish)
        source_session_id = state.fetch(:instance_session_id)
        publish_verified(state)
        transition_to(:destroy, expected_session_id: source_session_id)
      end
      self
    end

    # Publishes a driver artifact from a previously verified instance.
    #
    # @return the result of the driver's publish hook
    def publish
      ensure_publish_supported!
      state_file.with_publication_lock { publish_verified(guest_state(:publish)) }
    end

    def release_status_supported?
      driver.respond_to?(:release_status)
    end

    def release_status(artifact_id)
      unless release_status_supported?
        raise UserError, "The #{driver.class} driver does not report release status"
      end

      driver.release_status(artifact_id)
    end

    # Logs in to this instance by invoking a system command, provided by the
    # instance's transport. This could be an SSH command, telnet, or serial
    # console session.
    #
    # **Note** This method calls exec and will not return.
    #
    # @see Kitchen::LoginCommand
    # @see Transport::Base::Connection#login_command
    def login
      state = guest_state(:login)
      if state[:last_action].nil?
        raise UserError, "Instance #{to_str} has not yet been created"
      end

      lc = transport.connection(state).login_command

      debug(%{Login command: #{lc.command} #{lc.arguments.join(" ")} } \
        "(Options: #{lc.options})")
      Kernel.exec(*lc.exec_args)
    end

    # Executes an arbitrary command on this instance.
    #
    # @param command [String] a command string to execute
    def remote_exec(command)
      transport.connection(guest_state(:exec)) do |conn|
        conn.execute(command)
      end
    end

    # Perform package.
    #
    def package_action
      # The driver may acquire its own lifecycle lock inside package.
      state_file.with_publication_lock do
        banner "Packaging remote instance"
        driver.package(state_file.read)
      end
    end

    # Check system and configuration for common errors.
    #
    def doctor_action(state: nil)
      banner "The doctor is in"
      snapshot = Marshal.dump(state) if state
      # Each plugin reports its own problems as it finds them, so run all of
      # them and reduce afterwards. #any? would stop at the first plugin with
      # something to say and hide the rest.
      [driver, provisioner, transport, verifier].map do |obj|
        obj.doctor(snapshot ? Marshal.load(snapshot) : state_file.read)
      end.any?
    end

    def doctor_live_action
      DoctorChecks.new(self, state_file).call do |state|
        doctor_action(state:)
      end
    end

    # Returns a Hash of configuration and other useful diagnostic information.
    #
    # @return [Hash] a diagnostic hash
    def diagnose
      result = {}
      %i{
        platform state_file driver provisioner transport verifier lifecycle_hooks
      }.each do |sym|
        obj = send(sym)
        value = obj.respond_to?(:diagnose) ? obj.diagnose : :unknown
        paths = obj.class.sensitive_config_paths if obj.class.respond_to?(:sensitive_config_paths)
        result[sym] = paths && !paths.empty? && value.is_a?(Hash) ? Redaction.current.structure(value, paths:) : value
      end
      result
    end

    # Returns a Hash of configuration and other useful diagnostic information
    # associated with plugins (such as loaded version, class name, etc.).
    #
    # @return [Hash] a diagnostic hash
    def diagnose_plugins
      result = {}
      %i{driver provisioner verifier transport}.each do |sym|
        obj = send(sym)
        result[sym] = if obj.respond_to?(:diagnose_plugin)
                        obj.diagnose_plugin
                      else
                        :unknown
                      end
      end
      result
    end

    # Returns the last successfully completed action state of the instance.
    #
    # @return [String] a named action which was last successfully completed
    def last_action
      state_file.read[:last_action]
    end

    # Returns the error encountered on the last action on the instance
    #
    # @return [String] the message of the last error
    def last_error
      state_file.read[:last_error]
    end

    # Returns the current instance session identifier, if one has been
    # established.
    #
    # @return [String,nil] the current instance session id
    def current_session_id
      state_file.read[:instance_session_id]
    end

    # Returns the path to the text log file for this instance.
    #
    # @return [String,nil] the instance text log path
    def log_path
      logger.logdev_path
    end

    # Returns the path to the structured log file for this instance.
    #
    # @return [String,nil] the instance structured log path
    def structured_log_path
      logger.structured_logdev_path
    end

    # Returns the path to the state file for this instance.
    #
    # @return [String] the instance state file path
    def state_path
      state_file.path
    end

    # Returns normalized liveness status for this instance.
    #
    # @param probe [Boolean] whether to probe the transport as well
    # @return [Hash] normalized status data
    def status(probe: false)
      state = state_file.read
      result = driver_status(state)
      result[:transport_probe] = transport_probe(state) if probe
      result
    end

    # Clean up any per-instance resources before exiting.
    #
    # @return [void]
    def cleanup!
      @transport.cleanup! if @transport
    end

    private

    def ensure_publish_supported!
      return if driver.respond_to?(:publish)

      raise ActionFailed, "The #{driver.class} driver does not support publishing"
    end

    def publish_verified(state)
      if state[:publication_cleanup_pending]
        raise ActionFailed, "Already published. Run kitchen destroy to finish cleanup before building a new source"
      end

      unless state[:last_action] == "verify" && state[:last_error].nil? &&
          !state[:verification_in_progress] && !state[:verification_invalidated]
        raise ActionFailed, "Run kitchen verify successfully before publishing"
      end

      banner "Publishing #{to_str}"
      driver.publish(state)
    rescue UserError => e
      raise ActionFailed, e.message
    end

    # @return [StateFile] a state file object that can be read from or written
    #   to
    # @api private
    attr_reader :state_file

    # Validate the initial internal state of this object, raising an
    # exception if any preconditions are not met.
    #
    # @param options [Hash] options hash passed into the constructor
    # @raise [ClientError] if any validations fail
    # @api private
    def validate_options(options)
      %i{
        suite platform driver provisioner
        transport verifier state_file
      }.each do |k|
        next if options.key?(k)

        raise ClientError, "Instance#new requires option :#{k}"
      end
    end

    # If a plugin has declared via .no_parallel_for that it is not
    # thread-safe for certain actions, create a mutex to track it.
    #
    # @param plugin_class[Class] Kitchen::Plugin::Base
    # @api private
    def setup_plugin_mutexes(plugin_class)
      if plugin_class.serial_actions
        Kitchen.mutex.synchronize do
          self.class.mutexes ||= {}
          self.class.mutexes[plugin_class] = Mutex.new
        end
      end
    end

    # Perform any final configuration or preparation needed for the driver
    # object to carry out its duties.
    #
    # @api private
    def setup_driver
      @driver.finalize_config!(self)
      setup_plugin_mutexes(driver.class)
    end

    # Perform any final configuration or preparation needed for the lifecycle hooks
    # object to carry out its duties.
    #
    # @api private
    def setup_lifecycle_hooks
      lifecycle_hooks.finalize_config!(self)
    end

    # Perform any final configuration or preparation needed for the provisioner
    # object to carry out its duties.
    #
    # @api private
    def setup_provisioner
      @provisioner.finalize_config!(self)
      setup_plugin_mutexes(provisioner.class)
    end

    # Perform any final configuration or preparation needed for the transport
    # object to carry out its duties.
    #
    # @api private
    def setup_transport
      transport.finalize_config!(self)
      setup_plugin_mutexes(transport.class)
    end

    # Perform any final configuration or preparation needed for the verifier
    # object to carry out its duties.
    #
    # @api private
    def setup_verifier
      verifier.finalize_config!(self)
      setup_plugin_mutexes(verifier.class)
    end

    # Perform all actions in order from last state to desired state.
    #
    # @param desired [Symbol] a symbol representing the desired action state
    # @return [self] this instance, used to chain actions
    # @api private
    def transition_to(desired, expected_session_id: nil)
      adapter = driver.managed_vm_adapter if driver.respond_to?(:managed_vm_adapter)
      supports_lock = driver.respond_to?(:with_instance_lifecycle)
      if adapter && (!supports_lock || driver.method(:with_instance_lifecycle).owner == Driver::Base)
        raise ClientError, "The managed VM driver for #{name} must supply an instance lifecycle lock."
      end

      lifecycle = proc do
        result = nil
        state = state_file.read
        if expected_session_id && state[:instance_session_id] != expected_session_id
          raise ActionFailed, "Instance changed during publication. Check its current state before cleanup"
        end

        ManagedVMLifecycle.validate_owner!(state, adapter ? driver.class.name : nil)
        if expected_session_id
          # Even a failed pre_destroy hook must not make the artifact publishable again.
          state[:publication_cleanup_pending] = true
          action_runner.persist_state(state, :destroy, !!adapter)
        elsif state[:last_action] == "verify" && state[:last_error].nil?
          # A pre-hook can change the guest before ActionRunner starts. Keep the
          # last successful action for recovery, but revoke its publication pass.
          if %i{create destroy}.include?(desired)
            ManagedVMLifecycle.validate_record_key!(state) if adapter
          else
            ManagedVMLifecycle.validate_guest!(state, name)
          end
          invalidated = state.merge(verification_invalidated: true)
          action_runner.persist_state(invalidated, desired, !!adapter)
        end
        FSM.actions(state[:last_action], desired).each do |transition|
          if transition == :verify
            result = verify_action(adapter)
            next
          end

          hook_ran = false
          @lifecycle_hooks.run_with_hooks(transition, state_file, before_hook: -> { hook_ran = true }) do
            result = adapter ? send("#{transition}_action", adapter) : send("#{transition}_action")
          end
        rescue ManagedVMFailure => e
          # A driver may veto cleanup while a capture is pending. Restore only
          # our own checkpoint, after finally hooks, under the original locks.
          if invalidated && !hook_ran && %i{create destroy}.include?(transition) &&
              e.original.is_a?(ManagedVMLifecycle::StateUnchanged) && state_file.read == invalidated
            action_runner.persist_state(state, transition, !!adapter)
          end
          raise
        end
        result
      end
      supports_lock ? driver.with_instance_lifecycle(&lifecycle) : lifecycle.call
    rescue ManagedVMLifecycle::StateUnchanged => e
      raise ManagedVMLifecycle.failure(desired, name, e)
    end

    def guest_state(action)
      state = state_file.read
      validate_guest_access!(state)
      state
    rescue ManagedVMLifecycle::StateUnchanged => e
      raise ManagedVMLifecycle.failure(action, name, e)
    end

    def validate_guest_access!(state)
      return unless ManagedVMLifecycle.records(state)

      adapter = driver.managed_vm_adapter if driver.respond_to?(:managed_vm_adapter)
      ManagedVMLifecycle.validate_owner!(state, adapter ? driver.class.name : nil)
      ManagedVMLifecycle.validate_guest!(state, name)
    end

    # Perform the create action.
    #
    # @see Driver::Base#create
    # @return [self] this instance, used to chain actions
    # @api private
    def create_action(adapter = nil)
      perform_action(:create, "Creating", adapter)
    end

    # Perform the converge action.
    #
    # @see Provisioner::Base#call
    # @return [self] this instance, used to chain actions
    # @api private
    def converge_action(adapter = nil)
      elapsed = action(:converge, managed: !!adapter) do |state|
        banner "Converging #{to_str}..."
        provisioner.check_license
        provisioner.call(state)
      end
      with_current_action_metadata(:converge) do
        info("Finished converging #{to_str} #{Util.duration(elapsed.real)}.")
      end
      self
    end

    # Perform the setup action.
    #
    # @see Driver::Base#setup
    # @return [self] this instance, used to chain actions
    # @api private
    def setup_action(adapter = nil)
      elapsed = action(:setup, managed: !!adapter) do |state|
        banner "Setting up #{to_str}..."
      end
      with_current_action_metadata(:setup) do
        info("Finished setting up #{to_str} #{Util.duration(elapsed.real)}.")
      end
      self
    end

    # Perform the verify action.
    #
    # @see Driver::Base#verify
    # @return [self] this instance, used to chain actions
    # @api private
    def verify_action(adapter = nil)
      elapsed = action(:verify, managed: !!adapter) do |state|
        # Commit success only after the post and finally hooks have returned.
        @lifecycle_hooks.run_with_hooks(:verify, state_file) do
          banner "Verifying #{to_str}..."
          verifier.call(state)
        ensure
          # Post and finally hooks read connection details from the state file.
          action_runner.persist_state(state.merge(verification_in_progress: true), :verify, !!adapter)
        end
      end
      with_current_action_metadata(:verify) do
        info("Finished verifying #{to_str} #{Util.duration(elapsed.real)}.")
      end
      self
    end

    # Perform the destroy action.
    #
    # @see Driver::Base#destroy
    # @return [self] this instance, used to chain actions
    # @api private
    def destroy_action(adapter = nil)
      perform_action(:destroy, "Destroying", adapter) { state_file.destroy unless adapter }
    end

    # Perform an arbitrary action and provide useful logging.
    #
    # @param verb [Symbol] the action to be performed
    # @param output_verb [String] a verb representing the action, suitable for
    #   use in output logging
    # @yield perform optional work just after action has completed
    # @return [self] this instance, used to chain actions
    # @api private
    def perform_action(verb, output_verb, adapter = nil)
      elapsed = action(verb, managed: !adapter.nil?) do |state|
        banner "#{output_verb} #{to_str}..."
        if adapter
          ManagedVMLifecycle.new(adapter, state_file, driver.class.name, name).public_send(verb, state)
        else
          driver.public_send(verb, state)
        end
      end
      with_current_action_metadata(verb) do
        info("Finished #{output_verb.downcase} #{to_str}" \
          " #{Util.duration(elapsed.real)}.")
      end
      yield if block_given?
      self
    end

    # Times a call to an action block and handles any raised exceptions. This
    # method ensures that the last successfully completed action is persisted
    # to the state file. The last action state will either be the desired
    # action that is passed in or the previous action that was persisted to the
    # state file.
    #
    # @param what [Symbol] the action to be performed
    # @param block [Proc] a block to be called
    # @return [Benchmark::Tms] timing information for the given action
    # @raise [InstanceFailed] if a driver action fails to complete, signaled
    #   by a driver raising an ActionFailed exception. Typical reasons for this
    #   would be a driver create action failing, a chef convergence crashing
    #   in normal course of development, failing acceptance tests in the
    #   verify action, etc.
    # @raise [ActionFailed] if an unforeseen or unplanned exception is raised.
    #   This would usually indicate that a race condition was triggered, a
    #   bug exists in a driver, provisioner, or core, a transient IO error
    #   occurred, etc.
    # @api private
    def action(what, managed: false, &block)
      action_runner.call(what, managed:, &block)
    end

    # Writes a high level message for logging and/or output.
    #
    # In this case, all instance banner messages will be written to the common
    # Kitchen logger so that the high level flow of a run can be followed in
    # the kitchen.log file.
    #
    # @api private
    def banner(*args)
      Kitchen.logger.logdev && Kitchen.logger.logdev.banner(*args)
      if Kitchen.logger.structured_logdev
        Kitchen.logger.with_metadata(logger.metadata) do
          Kitchen.logger.structured_logdev.banner(*args)
        end
      end
      super
    end

    def action_runner
      @action_runner ||= ActionRunner.new(self, state_file)
    end

    def record_test_outcome(outcome, level, message)
      logger.with_metadata(kitchen_run_id: Kitchen.run_id, action: "test", test_outcome: outcome) do
        logger.structured_logdev&.public_send(level, message)
      end
    rescue IOError, SystemCallError
      # The structured report must not replace the test result.
      nil
    end

    def with_current_action_metadata(what)
      state = state_file.read
      logger.with_metadata(
        action: what.to_s,
        action_id: state[:last_action_id],
        instance_session_id: state[:instance_session_id],
        kitchen_run_id: state[:last_kitchen_run_id] || Kitchen.run_id
      ) do
        yield
      end
    end

    def driver_status(state)
      if driver.method(:status).arity == 0
        return unknown_driver_status(
          "Driver status method does not accept Kitchen state"
        )
      end

      normalize_driver_status(driver.status(state))
    rescue Exception => e # rubocop:disable Lint/RescueException
      unknown_driver_status(e.message, e.class.name)
    end

    def normalize_driver_status(status)
      status = Util.symbolized_hash(status || {})
      {
        live: status[:live],
        state: status[:state] || "unknown",
        source: status[:source] || "driver",
        resource_id: status[:resource_id],
        message: status[:message],
        checked_at: status[:checked_at] || Time.now.utc.iso8601,
      }.compact
    end

    def unknown_driver_status(message, error = nil)
      {
        live: nil,
        state: "unknown",
        source: "driver",
        error:,
        message:,
        checked_at: Time.now.utc.iso8601,
      }.compact
    end

    def transport_probe(state)
      return not_created_transport_probe if state[:last_action].nil?

      validate_guest_access!(state)
      transport.connection(state, &:wait_until_ready)
      {
        reachable: true,
        state: "reachable",
        source: "transport",
        message: "Transport connection succeeded",
        checked_at: Time.now.utc.iso8601,
      }
    rescue Exception => e # rubocop:disable Lint/RescueException
      {
        reachable: false,
        state: "unreachable",
        source: "transport",
        error: e.class.name,
        message: e.message,
        checked_at: Time.now.utc.iso8601,
      }
    ensure
      transport.cleanup! if transport
    end

    def not_created_transport_probe
      {
        reachable: false,
        state: "not_created",
        source: "transport",
        message: "Instance has not yet been created",
        checked_at: Time.now.utc.iso8601,
      }
    end

    # Coordinates one instance action, including state persistence, plugin
    # serialization, and failure wrapping.
    class ActionRunner
      def initialize(instance, state_file)
        @instance = instance
        @state_file = state_file
      end

      # Runs one instance action, wrapping it in structured logging metadata
      # and benchmarking, and serializing it when the action is registered as
      # non-concurrent.
      #
      # @param what [Symbol] the action to run
      # @yield the action body, given the current state hash
      # @return [void]
      # @raise [ActionFailed] if the state file could not be read or the action
      #   did not complete
      # @api private
      def call(what, managed: false, &block)
        state = nil
        begin
          state = state_file.read
        rescue ::StandardError => e
          log_failure(what, e)
          raise ActionFailed,
            "Failed to complete ##{what} action: [#{e.message}]", e.backtrace
        end

        action_id = new_id
        session_id = state[:instance_session_id] || new_id
        instance.logger.with_metadata(
          action: what.to_s,
          action_id:,
          instance_session_id: session_id,
          kitchen_run_id: Kitchen.run_id
        ) do
          ManagedVMLifecycle.validate_owner!(state, managed ? instance.driver.class.name : nil)
          unless %i{create destroy}.include?(what)
            ManagedVMLifecycle.validate_guest!(state, instance.name)
          end
          elapsed = Benchmark.measure do
            synchronize_or_call(what, state, &block)
          end
          if managed && what == :destroy
            remove_managed_state
            skip_write = true
          end
          record_attempt(state, what, action_id, session_id)
          state[:last_action] = what.to_s
          state[:last_error] = nil
          elapsed
        rescue ActionFailed => e
          log_failure(what, e)
          record_attempt(state, what, action_id, session_id)
          state[:last_error] = e.class.name
          skip_write = e.is_a?(ManagedVMLifecycle::StateUnchanged)
          if skip_write || (managed && %i{create destroy}.include?(what))
            raise ManagedVMLifecycle.failure(what, instance.name, e)
          end

          raise(InstanceFailure, failure_message(what) +
            "  Please see .kitchen/logs/#{instance.name}.log for more details", e.backtrace)
        rescue ::StandardError => e
          log_failure(what, e)
          record_attempt(state, what, action_id, session_id)
          state[:last_error] = e.class.name
          raise ActionFailed,
            "Failed to complete ##{what} action: [#{e.message}]", e.backtrace
        ensure
          persist_state(state, what, managed) unless skip_write
        end
      end

      private

      attr_reader :instance, :state_file

      def remove_managed_state
        state_file.destroy!
      rescue SystemCallError => e
        raise ManagedVMLifecycle::StateUnchanged, "Kitchen could not clear saved state. " \
          "Check permissions for #{state_file.path}. (#{e.message})"
      end

      def persist_state(state, what, managed)
        return state_file.write(state) unless managed || ManagedVMLifecycle.records(state)

        state_file.write_atomically(state)
      rescue SystemCallError, IOError => e
        raise unless managed || ManagedVMLifecycle.records(state)

        failure = "Could not save VM progress. Check permissions and free space for #{state_file.path}. (#{e.message})"
        raise ManagedVMLifecycle.failure(what, instance.name, failure, state_write_failed: true)
      end

      public :persist_state

      def synchronize_or_call(what, state)
        plugin_class = plugin_class_for_action(what)
        if Array(plugin_class.serial_actions).include?(what)
          instance.debug("#{instance.to_str} is synchronizing on #{plugin_class}##{what}")
          instance.class.mutexes[plugin_class].synchronize do
            instance.debug("#{instance.to_str} is messaging #{plugin_class}##{what}")
            yield(state)
          end
        else
          yield(state)
        end
      end

      def plugin_class_for_action(what)
        {
          create: instance.driver,
          setup: instance.transport,
          converge: instance.provisioner,
          verify: instance.verifier,
          destroy: instance.driver,
        }[what].class
      end

      def log_failure(what, e)
        return if instance.logger.logdev.nil? && instance.logger.structured_logdev.nil?

        message = failure_message(what)
        code = FailureGuidance.code_for(e)
        [instance.logger.logdev, instance.logger.structured_logdev].compact.each do |logdev|
          if code && logdev == instance.logger.structured_logdev
            logdev.action_failure(message, code)
          else
            logdev.error(message)
          end
          Error.formatted_trace(e).each { |line| logdev.error(line) }
        end
      end

      def failure_message(what)
        "#{what.capitalize} failed on instance #{instance.to_str}."
      end

      def record_attempt(state, what, action_id, session_id)
        state.delete(:verification_invalidated)
        state.delete(:verification_in_progress) if what == :verify
        state[:instance_session_id] = session_id
        state[:last_attempted_action] = what.to_s
        state[:last_action_id] = action_id
        state[:last_kitchen_run_id] = Kitchen.run_id
      end

      def new_id
        SecureRandom.uuid
      end
    end

    # The simplest finite state machine pseudo-implementation needed to manage
    # an Instance.
    #
    # @api private
    # @author Fletcher Nichol <fnichol@nichol.ca>
    class FSM
      # Returns an Array of all transitions to bring an Instance from its last
      # reported transitioned state into the desired transitioned state.
      #
      # @param last [String,Symbol,nil] the last known transitioned state of
      #   the Instance, or `nil` for unknown or no history
      # @param desired [String,Symbol] the desired transitioned state for the
      #   Instance
      # @return [Array<Symbol>] an Array of transition actions to perform
      # @api private
      def self.actions(last, desired)
        last_index = index(last)
        desired_index = index(desired)

        if last_index == desired_index || last_index > desired_index
          Array(TRANSITIONS[desired_index])
        else
          TRANSITIONS.slice(last_index + 1, desired_index - last_index)
        end
      end

      # The instance state lifecycle, ordered from least to most converged.
      #
      # @return [Array<Symbol>] ordered state names
      # @api private
      TRANSITIONS = %i{destroy create converge setup verify}.freeze

      # Determines the index of a state in the state lifecycle vector. Whoa.
      #
      # @param transition [Symbol,#to_sym] a state
      # @return [Integer] the index position
      # @api private
      def self.index(transition)
        if transition.nil?
          0
        else
          TRANSITIONS.find_index { |t| t == transition.to_sym }
        end
      end
    end
  end
end
