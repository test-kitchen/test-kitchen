#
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

require_relative "../command"

module Kitchen
  module Command
    # Check for common system or configuration problems.
    #
    class Doctor < Kitchen::Command::Base
      # Invoke the command.
      def call
        results = options[:exact] ? [exact_instance] : parse_subcommand(args.first)
        if results.empty?
          error("No instances configured, cannot check configuration. Please check your .kitchen.yml and confirm it has platform and suites sections.")
          exit(1)
        end
        # By default only doctor the first instance to avoid output spam.
        results = [results.first] unless options[:all]
        # Doctor every instance before deciding the outcome. #any? would
        # stop at the first instance reporting a problem and skip the rest.
        failed = results.map do |instance|
          debug "Doctor on #{instance.name}."
          problem = instance.doctor_action
          live_problem = instance.doctor_live_action if options[:exact] || live_on_terminal?
          problem || live_problem
        end.any?
        exit(1) if failed
      end

      private

      def exact_instance
        raise UserError, "Provide one instance name with --exact." unless args.size == 1

        config.instances.get(args.first) || raise(UserError, "No instance named #{args.first.inspect}, try running `kitchen list`.")
      end

      def live_on_terminal?
        $stdin.tty? && $stdout.tty? && ENV["CI"].to_s.empty?
      end
    end
  end
end
