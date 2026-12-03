# Copyright 2026 Dan Webb
# SPDX-License-Identifier: Apache-2.0

require "tmpdir" unless defined?(Dir.mktmpdir)
require_relative "catalog"

module Kitchen
  module Box
    # Adapts Vagrant box metadata to the shared catalogue.
    class Registry
      BOX_NAME = %r{\A[A-Za-z0-9][A-Za-z0-9_.-]*/[A-Za-z0-9][A-Za-z0-9_.-]*\z}.freeze
      MAX_METADATA_BYTES = 4 * 1024 * 1024

      def initialize(origin, metadata_url: nil)
        @origin = origin
        @metadata_url = metadata_url
      end

      def catalog(name, provider)
        url = @metadata_url || box_url(name)
        Dir.mktmpdir("kitchen-box-metadata-") do |stage|
          file = File.join(stage, "metadata.json")
          RemoteArchive.new(url).download(file, max_bytes: MAX_METADATA_BYTES)
          metadata = JSON.parse(File.read(file))
          Catalog.new("registry metadata for #{name}", remote_records: records(metadata, name, provider))
        end
      rescue JSON::ParserError
        raise UserError, "Invalid JSON in box registry metadata", cause: nil
      rescue SystemCallError, IOError => e
        raise UserError, "Cannot read box registry metadata (#{e.class})", cause: nil
      end

      private

      def box_url(name)
        raise UserError, "Registry box names must use namespace/name" unless BOX_NAME.match?(name)
        raise UserError, "Set driver.box_registry to an HTTP(S) origin" unless RemoteArchive.valid_url?(@origin)

        origin = URI.parse(@origin)
        unless ["", "/"].include?(origin.path) && !origin.query
          raise UserError, "Set driver.box_registry to an HTTP(S) origin"
        end

        origin.path = "/api/v1/box/#{name}"
        origin.to_s
      end

      def records(metadata, name, provider)
        unless metadata.is_a?(Hash) && metadata["name"] == name && metadata["versions"].is_a?(Array)
          raise UserError, "Registry metadata does not describe the requested box"
        end

        metadata["versions"].flat_map do |version|
          unless version.is_a?(Hash) && version["providers"].is_a?(Array)
            raise UserError, "Invalid version in box registry metadata"
          end
          next [] if version["status"] && version["status"] != "active"

          version["providers"].filter_map do |artifact|
            unless artifact.is_a?(Hash)
              raise UserError, "Invalid provider in box registry metadata"
            end
            next unless artifact["name"] == provider && artifact["architecture"] == Catalog.host_architecture

            unless artifact["checksum_type"] == "sha256"
              raise UserError, "Registry archive requires a SHA-256 checksum"
            end

            { "name" => name, "version" => version["version"], "provider" => provider,
              "architecture" => artifact["architecture"], "url" => artifact["url"],
              "sha256" => artifact["checksum"], "bytes" => artifact["bytes"] }
          end
        end
      end
    end
  end
end
