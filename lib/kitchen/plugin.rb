#
# Author:: Fletcher Nichol (<fnichol@nichol.ca>)
#
# Copyright (C) 2012, Fletcher Nichol
# Copyright (C) 2018, Chef Software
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

require_relative "errors"
require_relative "util"

module Kitchen
  # Namespace for plugin loading and the shared plugin base class.
  #
  # @author Fletcher Nichol <fnichol@nichol.ca>
  module Plugin
    # Returns an instance of a plugin given a type, name, and config.
    #
    # @param type [Module] a `Kitchen::<Module>` of one of the plugin types
    #   (Driver, Provisioner, Transport, Verifier)
    # @param plugin [String] a plugin name, which will be constantized
    # @param config [Hash] a configuration hash to initialize the plugin
    # @return [Kitchen::<Module>::Base] a plugin instance
    # @raise [ClientError] if a plugin instance could not be created
    # @raise [UserError] if the plugin's dependencies could not be met
    def self.load(type, plugin, config)
      type_name = Kitchen::Util.snake_case(type.name.split("::").last)
      first_load = require("kitchen/#{type_name}/#{plugin}")

      str_const = Kitchen::Util.camel_case(plugin)
      klass = type.const_get(str_const)
      object = klass.new(config)
      pending = @diagnostic_loads&.delete(klass)
      object.verify_dependencies if first_load || pending
      object
    rescue UserError
      raise
    rescue NameError => e
      raise ClientError, "Could not load the '#{plugin}' #{type_name}. Error: #{e.message}"
    rescue LoadError => e
      available_plugins = plugins_available(type_name)
      error_message = if available_plugins.include?(plugin)
                        e.message
                      else
                        " Did you mean: #{available_plugins.join(", ")} ?" \
                        " Please ensure that your #{type_name} is installed as a gem or included" \
                        " in your Gemfile if using Bundler."
                      end
      raise ClientError, "Could not load the '#{plugin}' #{type_name} from the load path." + error_message
    end

    # Return the plugin names that an unnamed section can resolve to.
    def self.default_plugin_names(type)
      require_relative type
      default = Kitchen.const_get(Util.camel_case(type)).const_get(:DEFAULT_PLUGIN)
      type == "transport" ? [default, Transport::DEFAULT_WINDOWS_PLUGIN] : [default]
    end

    # Look up declarations without constructing a plugin or evaluating its
    # defaults. Dependency verification still runs on the first real load.
    def self.sensitive_config_paths(type, plugin)
      return [] unless plugin.match?(/\A[a-zA-Z0-9_-]+\z/)

      require_relative type
      first_load = require("kitchen/#{type}/#{plugin}")
      klass = Kitchen.const_get(Util.camel_case(type)).const_get(Util.camel_case(plugin), false)
      (@diagnostic_loads ||= {})[klass] = true if first_load
      klass.respond_to?(:sensitive_config_paths) ? klass.sensitive_config_paths : []
    rescue LoadError, SyntaxError, ::StandardError
      []
    end

    # given a type of plugin, searches the Ruby load path for plugins of that
    # type based on the path+naming convention that plugin loading is based upon
    #
    # @param plugin_type [String] the name of a plugin type (e.g. driver,
    #   provisioner, transport, verifier)
    # @return [Array<String>] a collection of Ruby filenames that are probably
    #   plugins of the given type
    def self.plugins_available(plugin_type)
      $LOAD_PATH.map { |load_path| Dir[File.expand_path("kitchen/#{plugin_type}/*.rb", load_path)] }
        .reject(&:empty?)
        .flatten
        .uniq
        .select { |plugin_path| File.readlines(plugin_path).grep(/^\s*class \w* </).any? }
        .map { |plugin_path| File.basename(plugin_path).gsub(/\.rb$/, "") }
        .reject { |plugin_name| plugin_name == "base" }
        .sort
    end
  end
end
