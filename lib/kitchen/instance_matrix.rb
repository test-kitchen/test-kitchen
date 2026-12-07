# SPDX-License-Identifier: Apache-2.0

require_relative "collection"
require_relative "platform"
require_relative "suite"

module Kitchen
  # The configured suite/platform pairs, independent of plugins and state.
  # @api private
  class InstanceMatrix
    def initialize(data)
      @data = data
    end

    def platforms
      @platforms ||= Collection.new(@data.platform_data.map { |platform| Platform.new(platform) })
    end

    def suites
      @suites ||= Collection.new(@data.suite_data.map { |suite| Suite.new(suite) })
    end

    def self.each_pair(configuration)
      return enum_for(__method__, configuration) unless block_given?

      configuration.suites.each do |suite|
        configuration.platforms.each do |platform|
          yield suite, platform if platform_selected?(suite, platform)
        end
      end
    end

    def self.name_for(suite, platform)
      "#{suite.name}-#{platform.name}".gsub(%r{[_,/]}, "-").delete(".")
    end

    def self.platform_selected?(suite, platform)
      if !suite.includes.empty?
        suite.includes.include?(platform.name)
      elsif !suite.excludes.empty?
        !suite.excludes.include?(platform.name)
      else
        true
      end
    end
    private_class_method :platform_selected?
  end
end
