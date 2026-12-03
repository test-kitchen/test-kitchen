require_relative "base"
require_relative "../errors"
require_relative "../managed_vm_lifecycle"
require "English"

module Kitchen
  class LifecycleHook
    # A lifecycle hook that runs a command on the instance itself, over the
    # instance's configured transport.
    class Remote < Base
      # Execute a specific remote command hook.
      #
      # @return [void]
      def run
        state = state_file.read
        return unless guest_available?(state, $ERROR_INFO)

        # Check if we're in a state that makes sense to even try.
        unless instance.last_action
          if hook[:skippable]
            # Just not even trying.
            return
          else
            raise UserError, "Cannot use remote lifecycle hooks during phases when the instance is not available"
          end
        end

        begin
          conn = instance.transport.connection(state)
          conn.execute(command)
        rescue Kitchen::Transport::TransportFailed => e
          if hook[:skippable] && e.message.match(/^SSH exited \(\d{1,3}\) for command: \[.+\]$/)
            logger.debug("Skipping remote lifecycle hook #{command.inspect}: #{e.message}")
            return
          end

          raise
        end
      end

      private

      def guest_available?(state, action_failure)
        ManagedVMLifecycle.validate_guest!(state, instance.name) if ManagedVMLifecycle.records(state)
        true
      rescue ManagedVMLifecycle::StateUnchanged => e
        # A managed guest may already be gone. Let the adapter finish teardown.
        raise unless phase.to_sym == :destroy || hook[:skippable] || action_failure

        logger.debug("Skipping remote lifecycle hook #{command.inspect}: #{e.message}")
        false
      end

      # @return [String] the command to run on the instance
      def command
        hook.fetch(:remote)
      end
    end
  end
end
