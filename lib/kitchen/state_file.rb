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

autoload :YAML, "yaml"
require "tempfile" unless defined?(Tempfile)

module Kitchen
  # Exception class for any exceptions raised when reading and parsing a state
  # file from disk
  class StateFileLoadError < StandardError; end

  # State persistence manager for instances between actions and invocations.
  #
  # @author Fletcher Nichol <fnichol@nichol.ca>
  class StateFile
    # Constructs a new instance taking the kitchen root and instance name.
    #
    # @param kitchen_root [String] path to the Kitchen project's root directory
    # @param name [String] name of the instance representing this state
    def initialize(kitchen_root, name)
      @file_name = File.expand_path(
        File.join(kitchen_root, ".kitchen", "#{name}.yml")
      )
    end

    # Keep lifecycle changes and publication mutually exclusive across processes.
    # Drivers can acquire their own lifecycle lock inside this separate lock.
    def with_publication_lock
      FileUtils.mkdir_p(File.dirname(file_name))
      File.open("#{file_name}.publish.lock", File::RDWR | File::CREAT, 0o600) do |file|
        unless file.flock(File::LOCK_EX | File::LOCK_NB)
          raise ActionFailed, "Lifecycle action or publication already running for #{File.basename(file_name, ".yml")}"
        end

        yield
      end
    end

    # Reads and loads an instance's state into a Hash data structure which is
    # returned.
    #
    # @return [Hash] a hash representation of an instance's state
    # @raise [StateFileLoadError] if there is a problem loading the state file
    #   from disk and loading it into a Hash
    def read
      if File.exist?(file_name) && !File.empty?(file_name)
        Util.symbolized_hash(deserialize_string(read_file))
      else
        {}
      end
    end

    # Serializes the state hash and writes a state file to disk.
    #
    # @param state [Hash] the current state of the instance
    def write(state)
      dir = File.dirname(file_name)
      serialized_string = serialize_hash(Util.stringified_hash(state))

      FileUtils.mkdir_p(dir) unless File.directory?(dir)
      File.open(file_name, "wb") { |f| f.write(serialized_string) }
    end

    # Replaces managed VM state without truncating the previous checkpoint.
    def write_atomically(state)
      dir = File.dirname(file_name)
      serialized_string = serialize_hash(Util.stringified_hash(state))
      FileUtils.mkdir_p(dir) unless File.directory?(dir)

      Tempfile.create(".kitchen-state", dir) do |file|
        file.binmode
        file.write(serialized_string)
        file.fsync
        file.close
        File.rename(file.path, file_name)
      end
    end

    # Destroys a state file on disk if it exists.
    def destroy
      FileUtils.rm_f(file_name) if File.exist?(file_name)
    end

    # Removes managed VM state, surfacing failures that would prevent cleanup.
    def destroy!
      File.unlink(file_name)
    rescue Errno::ENOENT
      nil
    end

    # Returns a Hash of configuration and other useful diagnostic information.
    #
    # @return [Hash] a diagnostic hash
    def diagnose
      raw = read
      result = {}
      raw.keys.sort.each { |k| result[k] = raw[k] }
      result
    end

    # Returns the absolute path to the state file.
    #
    # @return [String] absolute path to the state file on disk
    def path
      file_name
    end

    private

    # @return [String] absolute path to the yaml state file on disk
    # @api private
    attr_reader :file_name

    # @return [String] a string representation of the yaml state file
    # @api private
    def read_file
      File.read(file_name)
    end

    # Parses a YAML string and returns a Hash.
    #
    # @param string [String] a yaml document as a string
    # @return [Hash] a hash
    # @raise [StateFileLoadError] if the string document cannot be parsed
    # @api private
    def deserialize_string(string)
      result = YAML.safe_load(string)
      return result if result.is_a?(Hash)

      raise StateFileLoadError, "Error parsing #{file_name} (expected a Hash)"
    rescue SyntaxError, Psych::Exception => ex
      raise StateFileLoadError, "Error parsing #{file_name} (#{ex.message})"
    end

    # Serializes a Hash into a YAML string.
    #
    # @param hash [Hash] a hash
    # @return [String] a yaml document as a string
    # @api private
    def serialize_hash(hash)
      ::YAML.dump(hash)
    end
  end
end
