# SPDX-License-Identifier: Apache-2.0

require_relative "errors"

module Kitchen
  # Shell adapters share one context check and one read-only discovery path.
  # @api private
  module Completion
    SHELLS = %w{bash zsh fish}.freeze
    INSTANCE_COMMANDS = %w{create converge setup verify destroy test build publish list diagnose login logs doctor exec}.freeze
    INSTANCE_POSITION = "instances\0".freeze

    def self.script(shell)
      unless SHELLS.include?(shell)
        raise UserError, "Unknown completion shell #{shell.inspect}. Choose bash, zsh, or fish."
      end

      File.read(File.join(__dir__, "completion", shell))
    end

    def self.query(args, output)
      shell, *words = args
      case shell
      when "bash"
        line, current_word = words
        return unless line && current_word

        command, prefix, *preceding = bash_context(line)
      when "zsh", "fish"
        command, prefix, *preceding = words
      else
        return
      end
      return unless prefix && instance_position?(command, prefix, preceding)

      output.binmode
      output.write(INSTANCE_POSITION)
      names = candidates(prefix, after_options: preceding.include?("--"))
      names << "status" if command == "publish" && preceding.empty? && "status".start_with?(prefix)
      names.uniq.sort.each do |name|
        # Readline replaces the text after the last unquoted word break.
        name = name.delete_prefix(prefix.delete_suffix(current_word)) if shell == "bash" && prefix.end_with?(current_word)
        output.write(name, "\0")
      end
    end

    def self.instance_position?(command, prefix, preceding)
      command = "list" if command == "status"
      if command == "snapshot" && preceding.first == "export"
        command = "snapshot_export"
        preceding = preceding.drop(1)
      elsif command == "publish" && preceding.first == "status"
        command = "release_status"
        preceding = preceding.drop(1)
      elsif !INSTANCE_COMMANDS.include?(command)
        return false
      end
      return false if prefix.start_with?("-") && !preceding.include?("--")
      if preceding.none? { |word| word.start_with?("-") }
        return preceding.empty? || command == "test"
      end

      positional_with_options?(command, preceding)
    end

    def self.positional_with_options?(command, preceding)
      require "thor/parser" unless defined?(Thor::Options)
      require "thor/error" unless defined?(Thor::Error)
      require "thor/core_ext/hash_with_indifferent_access" unless defined?(Thor::CoreExt::HashWithIndifferentAccess)
      require_relative "selector_options"

      definitions = SelectorOptions.for(command.tr("-", "_").to_sym).to_h do |name, attributes|
        # A required option can still be supplied after the selector.
        [name, Thor::Option.new(name, attributes.merge(required: false))]
      end
      options = Thor::Options.new(definitions)
      # A positional probe is left over by Thor. A pending option consumes it
      # or rejects it, so option values never receive instance suggestions.
      probe = +"kitchen-instance-position"
      options.parse([*preceding, probe])
      options.check_unknown!
      operands = options.remaining
      operands.last.equal?(probe) && (command == "test" || operands.length == 1)
    rescue Thor::Error
      false
    end

    def self.candidates(prefix, after_options:)
      require_relative "data_munger"
      require_relative "instance_matrix"
      require_relative "loader/yaml"

      loader = Loader::YAML.from_environment(static_only: true)
      matrix = InstanceMatrix.new(DataMunger.new(loader.read))
      InstanceMatrix.each_pair(matrix).filter_map do |suite, platform|
        name = InstanceMatrix.name_for(suite, platform)
        if !name.match?(/[[:cntrl:]]/) && (after_options || !name.start_with?("-")) && name.start_with?(prefix)
          name
        end
      end.uniq.sort
    rescue UserError, ClientError, Psych::Exception, SystemCallError, EncodingError,
      ArgumentError, RegexpError, TypeError, NoMethodError, SystemStackError
      []
    end

    # Bash supplies the text of the current simple command. Parse its quotes
    # without expanding it, preserving both attached options and an open quote
    # at the cursor. Bash's COMP_WORDS splits at characters such as = and :.
    def self.bash_context(line)
      words = []
      word = +""
      quote = nil
      escaped = false
      started = false
      line.each_char do |character|
        if escaped
          word << "\\" if quote == '"' && !%q{"\$}.include?(character) && character != "\x60"
          word << character
          escaped = false
        elsif character == "\\" && quote != "'"
          escaped = started = true
        elsif quote
          if character == quote
            quote = nil
          else
            word << character
          end
        elsif character == "'" || character == '"'
          quote = character
          started = true
        elsif character.match?(/[ \t\n]/)
          if started
            words << word
            word = +""
            started = false
          end
        else
          word << character
          started = true
        end
      end
      word << "\\" if escaped
      words.shift
      [words.shift, word, *words]
    end
    private_class_method :instance_position?, :positional_with_options?, :candidates, :bash_context
  end
end
