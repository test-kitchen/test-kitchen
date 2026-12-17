# Copyright 2026 Dan Webb
# SPDX-License-Identifier: Apache-2.0

require "json" unless defined?(JSON)
require "tmpdir" unless defined?(Dir.mktmpdir)
require "kitchen/errors"

module Kitchen
  module Box
    # Publishes an archive built from a driver's checked export payload.
    class Package
      def initialize(output, provider:, architecture:)
        @output = File.expand_path(output)
        unless architecture.is_a?(String) && !architecture.strip.empty?
          raise ActionFailed, "Package requires the exported VM architecture"
        end

        @metadata = { provider: provider, architecture: architecture }
      end

      # The driver exports into the yielded directory and returns its top-level payload names.
      # The runner must raise on failure or return false or an unsuccessful Process::Status.
      def publish(runner:, before_publish: nil)
        if File.exist?(@output) || File.symlink?(@output)
          raise ActionFailed, "Package already exists: #{@output}"
        end

        Dir.mktmpdir(".kitchen-package-", File.dirname(@output)) do |stage|
          payload = File.join(stage, "payload")
          Dir.mkdir(payload)
          names = yield payload
          validate_names(names)
          File.write(File.join(payload, "metadata.json"), JSON.generate(@metadata),
            mode: File::WRONLY | File::CREAT | File::EXCL)
          archive = File.join(stage, "package.box")
          result = runner.call("/usr/bin/tar", "-cf", archive, "-C", payload, "--", "metadata.json", *names)
          if result == false || (result.is_a?(Process::Status) && !result.success?)
            raise ActionFailed, "Cannot package box #{@output}: tar failed"
          end

          File.chmod(0o600, archive)
          if before_publish&.call == false
            raise ActionFailed, "Cannot package box #{@output}: final source check failed"
          end

          link_archive(archive)
        end
        @output
      rescue SystemCallError, IOError => e
        raise ActionFailed, "Cannot package box #{@output}: #{e.message}"
      end

      private

      def validate_names(names)
        valid = names.is_a?(Array) && !names.empty? && names.all? do |name|
          name.is_a?(String) && name.match?(%r{\A[^/\\:\x00]+\z}) && !%w{. .. metadata.json}.include?(name)
        end
        raise ActionFailed, "Package payload must contain top-level names other than metadata.json" unless valid
      end

      def link_archive(archive)
        File.link(archive, @output)
      rescue Errno::EEXIST
        raise ActionFailed, "Package already exists: #{@output}"
      end
    end
  end
end
