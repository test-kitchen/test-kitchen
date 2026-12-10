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

require_relative "../../vendor/hash_recursive_merge"
require_relative "../util"
require "psych" unless defined?(Psych)
require "yaml" unless defined?(YAML)

require_relative "../plugin"

module Kitchen
  # Namespace for configuration loaders, which turn on-disk configuration
  # into the raw data hash Test Kitchen operates on.
  #
  # @author Fletcher Nichol <fnichol@nichol.ca>
  module Loader
    # YAML file loader for Test Kitchen configuration. This class is
    # responsible for parsing the main YAML file and the local YAML if it
    # exists. Local file configuration will win over the default configuration.
    # The client of this class should not require any YAML loading or parsing
    # logic.
    #
    # @author Fletcher Nichol <fnichol@nichol.ca>
    class YAML
      # Use the same configuration paths for the CLI and completion.
      def self.from_environment(**options)
        new(
          project_config: ENV["KITCHEN_YAML"] || ENV["KITCHEN_YML"],
          local_config: ENV["KITCHEN_LOCAL_YAML"] || ENV["KITCHEN_LOCAL_YML"],
          global_config: ENV["KITCHEN_GLOBAL_YAML"] || ENV["KITCHEN_GLOBAL_YML"],
          **options
        )
      end

      # Creates a new loader that can parse and load YAML files.
      #
      # @param options [Hash] configuration for a new loader
      # @option options [String] :project_config path to the Kitchen
      #   config YAML file (default: `./kitchen.yml`)
      # @option options [String] :local_config path to the Kitchen local
      #   config YAML file (default: `./kitchen.local.yml`)
      # @option options [String] :global_config path to the Kitchen global
      #   config YAML file (default: `$HOME/.kitchen/config.yml`)
      # @option options [String] :process_erb whether or not to process YAML
      #   through an ERB processor (default: `true`)
      # @option options [String] :process_local whether or not to process a
      #   local kitchen YAML file, if it exists (default: `true`)
      # @option options [Boolean] :static_only reject ERB and read regular files only
      def initialize(options = {})
        @config_file =
          File.expand_path(options[:project_config] || default_config_file)
        @local_config_file =
          File.expand_path(options[:local_config] || default_local_config_file)
        @global_config_file =
          File.expand_path(options[:global_config] || default_global_config_file)

        @process_erb = options.fetch(:process_erb, true)
        @process_local = options.fetch(:process_local, true)
        @process_global = options.fetch(:process_global, true)
        @static_only = options.fetch(:static_only, false)
      end

      # Reads, parses, and merges YAML configuration files and returns a Hash
      # of the merged data.
      #
      # @return [Hash] merged configuration data
      def read
        unless File.exist?(config_file)
          raise UserError, "Kitchen YAML file #{config_file} does not exist."
        end

        Util.symbolized_hash(combined_hash)
      end

      # Returns a Hash of configuration and other useful diagnostic information.
      #
      # @return [Hash] a diagnostic hash
      def diagnose
        result = {}
        result[:process_erb] = @process_erb
        result[:process_local] = @process_local
        result[:process_global] = @process_global
        result[:global_config] = diagnose_component(:global_yaml, global_config_file)
        result[:project_config] = diagnose_component(:yaml, config_file)
        result[:local_config] = diagnose_component(:local_yaml, local_config_file)
        result[:combined_config] = diagnose_component(:combined_hash)
        redact_configurations(result)
        result
      end

      # Files used to build the effective configuration, from lowest to highest priority.
      def configuration_paths
        paths = {}
        paths[:global] = global_config_file if @process_global
        paths[:project] = config_file
        paths[:local] = local_config_file if @process_local
        paths
      end

      private

      # @return [String] the absolute path to the Kitchen config YAML file
      # @api private
      attr_reader :config_file

      # @return [String] the absolute path to the Kitchen local config YAML
      #   file
      # @api private
      attr_reader :local_config_file

      # @return [String] the absolute path to the Kitchen global config YAML
      #   file
      # @api private
      attr_reader :global_config_file

      # Performs a prioritized recursive merge of several source Hashes and
      # returns a new merged Hash. There are 3 sources of configuration data:
      #
      # 1. local config
      # 2. project config
      # 3. global config
      #
      # The merge order is local -> project -> global, meaning that elements at
      # the top of the above list will be merged last, and have greater
      # precedence than elements at the bottom of the list.
      #
      # @return [Hash] a new merged Hash
      # @api private
      def combined_hash
        y = if @process_global
              normalize(global_yaml).rmerge(normalize(yaml))
            else
              normalize(yaml)
            end
        @process_local ? y.rmerge(normalize(local_yaml)) : y
      end

      # Loads and returns the Kitchen config YAML as a Hash.
      #
      # @return [Hash] the config hash
      # @api private
      def yaml
        parse_yaml_string(yaml_string(config_file), config_file)
      end

      # Loads and returns the Kitchen local config YAML as a Hash.
      #
      # @return [Hash] the config hash
      # @api private
      def local_yaml
        parse_yaml_string(yaml_string(local_config_file), local_config_file)
      end

      # Loads and returns the Kitchen global config YAML as a Hash.
      #
      # @return [Hash] the config hash
      # @api private
      def global_yaml
        parse_yaml_string(yaml_string(global_config_file), global_config_file)
      end

      # Loads a file to a string and optionally passes it through an ERb
      # process.
      #
      # @return [String] a file's contents as a string
      # @api private
      def yaml_string(file)
        if @static_only && File.exist?(file) && !File.file?(file)
          raise UserError, "Cannot read static Kitchen configuration from #{file}."
        end

        string = read_file(file)
        if @static_only
          raise UserError, "Kitchen configuration contains ERB in #{file}." if string.include?("<%")

          return string
        end

        @process_erb ? process_erb(string, file) : string
      end

      # Passes a string through ERb to evaluate any ERb blocks.
      #
      # @param string [String] the string to process
      # @param file [String] an absolute path to the file represented as the
      #   passed in string, used for error reporting
      # @return [String] a new string, passed through an ERb process
      # @raise [UserError] if an ERb parsing error occurs
      # @api private
      def process_erb(string, file)
        # Loading erb/version defines ERB before the renderer is available.
        require "erb" # rubocop:disable Chef/Ruby/UnlessDefinedRequire

        tpl = ERB.new(string)
        tpl.filename = file
        tpl.result
      rescue SyntaxError => e
        raise SyntaxError, erb_error_message(e, file), e.backtrace, cause: nil
      rescue ::StandardError => e
        raise UserError.new(erb_error_message(e, file), nil), cause: nil
      end

      def erb_error_message(error, file)
        line = error.backtrace_locations&.find { |frame| frame.path == file }&.lineno
        line ||= error.message[/^#{Regexp.escape(file)}:(\d+):/, 1]
        location = " at line #{line}" if line
        "Error parsing ERB content in #{file}#{location} (#{error.class}: #{Redaction::OMITTED}).\n" \
          "Please run `kitchen diagnose --no-instances --loader' to help debug your issue."
      end

      # Reads a file and returns its contents as a string.
      #
      # @param file [String] a path to a file
      # @return [String] the file's contents, or an empty string if the file
      #   does not exist
      # @api private
      def read_file(file)
        File.exist?(file.to_s) ? File.read(file) : ""
      end

      # Determines the default absolute path to the Kitchen config YAML file,
      # based on current working directory. We prefer `kitchen.yml` to the
      # older `.kitchen.yml`.
      #
      # @return [String] an absolute path to a Kitchen config YAML file
      # @api private
      def default_config_file
        if File.exist?(kitchen_yml) && File.exist?(dot_kitchen_yml)
          raise UserError, "Both #{kitchen_yml} and #{dot_kitchen_yml} found. Please use the un-dotted variant: #{kitchen_yml}."
        end

        if !File.exist?(kitchen_yml) && !File.exist?(dot_kitchen_yml)
          return kitchen_yml
        end

        File.exist?(kitchen_yml) ? kitchen_yml : dot_kitchen_yml
      end

      # The absolute path to an un-hidden Kitchen config YAML file.
      def kitchen_yml
        File.join(Dir.pwd, "kitchen.yml")
      end

      # The absolute path to a hidden Kitchen config YAML file.
      def dot_kitchen_yml
        File.join(Dir.pwd, ".kitchen.yml")
      end

      # Determines the default absolute path to the Kitchen local YAML file,
      # based on the base Kitchen config YAML file.

      # @return [String] an absolute path to a Kitchen local YAML file
      # @raise [UserError] if both dotted and undotted versions of the default
      #   local YAML file exist, e.g. both kitchen.local.yml and .kitchen.local.yml
      # @api private
      def default_local_config_file
        config_dir, default_local_config = File.split(config_file.sub(/(#{File.extname(config_file)})$/, '.local\1'))

        undot_config = default_local_config.sub(/^\./, "")
        dot_config = ".#{undot_config}"

        if File.exist?(File.join(config_dir, undot_config)) && File.exist?(File.join(config_dir, dot_config))
          raise UserError, "Both #{undot_config} and #{dot_config} found in #{config_dir}. Please use #{default_local_config} which matches your #{config_file}."
        end

        File.exist?(File.join(config_dir, dot_config)) ? File.join(config_dir, dot_config) : File.join(config_dir, undot_config)
      end

      # Determines the default absolute path to the Kitchen global YAML file,
      # based on the base Kitchen config YAML file.
      #
      # @return [String] an absolute path to a Kitchen global YAML file
      # @api private
      def default_global_config_file
        File.join(File.expand_path(ENV["HOME"]), ".kitchen", "config.yml")
      end

      # Generate a diagnose Hash for a particular YAML file Hash. If an error
      # occurs when loading the data, then a failure hash will be inserted
      # into the `:raw_data` sub-hash.
      #
      # @param component [Symbol] a YAML source component
      # @param file [String] the absolute path to a file which is used for
      #   reporting (default: `nil`)
      # @return [Hash] a hash data structure
      # @api private
      def diagnose_component(component, file = nil)
        return if file && !File.exist?(file)

        hash = begin
          send(component)
               rescue => e
                 failure_hash(e, file)
        end

        { filename: file, raw_data: hash }
      end

      PLUGIN_TYPES = %w{driver provisioner transport verifier}.freeze

      def redact_configurations(result)
        configs = result.values.grep(Hash).select { |entry| entry[:raw_data].is_a?(Hash) }
        sections = configs.flat_map { |entry| config_sections(entry[:raw_data]) }
        plugin_paths = PLUGIN_TYPES.to_h do |type|
          names = sections.flat_map { |section| plugin_names(section, type) }
          if sections.any? { |section| unnamed_plugin_config?(section, type) }
            names.concat(Plugin.default_plugin_names(type))
          end
          [type, names.uniq.to_h { |name| [name, Plugin.sensitive_config_paths(type, name)] }]
        end

        configs.each do |entry|
          data = entry[:raw_data]
          next if data.key?(:error)

          # Replace sections on the diagnostic copy, leaving loader data alone.
          entry[:raw_data] = redact_config_section(data, plugin_paths)
          data.each do |group, members|
            next unless %w{platforms suites}.include?(group.to_s) && members.is_a?(Array)

            entry[:raw_data][group] = members.map do |section|
              section.is_a?(Hash) ? redact_config_section(section, plugin_paths) : section
            end
          end
        end
      end

      def config_sections(data)
        groups = data.select { |key, _| %w{platforms suites}.include?(key.to_s) }
        [data, *groups.values.flat_map { |group| Array(group).grep(Hash) }]
      end

      def plugin_names(section, type)
        section.filter_map do |key, config|
          next unless key.to_s == type || (type == "driver" && key.to_s == "driver_plugin")

          plugin_name(config)
        end
      end

      def unnamed_plugin_config?(section, type)
        section.any? do |key, config|
          (key.to_s == type || (type == "driver" && key.to_s == "driver_config")) &&
            config.is_a?(Hash) && !plugin_name(config)
        end
      end

      def plugin_name(config)
        name = config.is_a?(Hash) ? config.transform_keys(&:to_s)["name"] : config
        name.to_s if name.is_a?(String) || name.is_a?(Symbol)
      end

      def redact_config_section(section, plugin_paths)
        section.dup.tap do |copy|
          section.each do |key, config|
            type = key.to_s
            type = "driver" if type == "driver_config"
            next unless PLUGIN_TYPES.include?(type) && config.is_a?(Hash)

            candidates = plugin_paths.fetch(type)
            names = key.to_s == "driver_config" ? plugin_names(section, type) : [plugin_name(config)].compact
            names = candidates.keys if names.empty?
            paths = candidates.values_at(*names).compact.flatten.uniq
            copy[key] = Redaction.current.structure(config, paths:) unless paths.empty?
          end
        end
      end

      # Generates a Hash representing a failure, given an Exception object.
      #
      # @param e [Exception] an exception
      # @param file [String] the absolute path to a file (default: `nil`)
      # @return [Hash] a hash data structure
      # @api private
      def failure_hash(e, file = nil)
        result = {
          error: {
            exception: e.inspect,
            message: e.message,
            backtrace: e.backtrace,
          },
        }
        result[:error][:raw_file] = Redaction::OMITTED if file
        result
      end

      # Destructively modify an object containing one or more hashes so that
      # the resulting formatted data can be consumed upstream.
      #
      # @param obj [Object] an object
      # @return [Object] an object
      # @api private
      def normalize(obj)
        if obj.is_a?(Hash)
          obj.inject({}) { |h, (k, v)| normalize_hash(h, k, v); h }
        else
          obj
        end
      end

      # Normalizes certain keys in the root of a data hash to be a proper
      # sub-hash in all cases. Specifically handled are the following cases:
      #
      # * If the value for certain keys (`"driver"`, `"provisioner"`,
      #   `"busser"`) are set to `nil`, a new Hash will be put in its place.
      # * If the value for certain keys is a String, then the value is
      #   converted to a new Hash with a default key pointing to the original
      #   String.
      #
      # Given a hash:
      #
      #   { "driver" => nil }
      #
      # this method would return:
      #
      #   { "driver" => {} }
      #
      # Given a hash:
      #
      #   { :driver => "coolbeans" }
      #
      # this method would return:
      #
      #   { :name => { "driver" => "coolbeans" } }
      #
      #
      # @param hash [Hash] the Hash to normalize
      # @param key [Symbol] the key to normalize
      # @param value [Object] the value to normalize
      # @api private
      def normalize_hash(hash, key, value)
        case key
        when "driver", "provisioner", "busser"
          hash[key] = if value.nil?
                        {}
                      elsif value.is_a?(String)
                        default_key = key == "busser" ? "version" : "name"
                        { default_key => value }
                      else
                        normalize(value)
                      end
        else
          hash[key] = normalize(value)
        end
      end

      # Parses a YAML string and returns a Hash.
      #
      # @param string [String] a yaml document as a string
      # @param file_name [String] an absolute path to the file represented as
      #   the passed in string, used for error reporting
      # @return [Hash] a hash
      # @raise [UserError] if the string document cannot be parsed
      # @api private
      def parse_yaml_string(string, file_name)
        return {} if string.nil? || string.empty?

        result = ::YAML.safe_load(string, permitted_classes: [Symbol], permitted_symbols: [], aliases: true) || {}
        unless result.is_a?(Hash)
          raise UserError, "Error parsing #{file_name} as YAML " \
            "(Result of parse was not a Hash, but was a #{result.class}).\n" \
            "Please run `kitchen diagnose --no-instances --loader' to help " \
            "debug your issue."
        end
        result
      rescue Psych::BadAlias => e
        raise e.exception("Error parsing #{file_name} as YAML (#{Redaction::OMITTED})."), cause: nil
      rescue Psych::SyntaxError, Psych::DisallowedClass => e
        location = " at line #{e.line}, column #{e.column}" if e.is_a?(Psych::SyntaxError)
        message = "Error parsing #{file_name} as YAML#{location}.\n" \
          "Please run `kitchen diagnose --no-instances --loader' to help debug your issue."
        raise UserError.new(message, nil), cause: nil
      end
    end
  end
end
