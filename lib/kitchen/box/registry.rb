# Copyright 2026 Dan Webb
# SPDX-License-Identifier: Apache-2.0

require "tmpdir" unless defined?(Dir.mktmpdir)
require_relative "catalog"

module Kitchen
  module Box
    # Adapts Vagrant box metadata to the shared catalogue.
    class Registry
      BOX_NAME = %r{\A[A-Za-z0-9][A-Za-z0-9_.-]*/[A-Za-z0-9][A-Za-z0-9_.-]*\z}
      MAX_METADATA_BYTES = 4 * 1024 * 1024

      def initialize(origin, metadata_url: nil, mirrors: nil, ca_file: nil, token_env: nil)
        if !mirrors.nil? && !Catalog.valid_mirrors?(mirrors)
          raise UserError, "Registry archive mirrors must be a nonempty list of supported URLs"
        end
        if !token_env.nil? && (!token_env.is_a?(String) || !token_env.ascii_only? || !/\A[A-Za-z_][A-Za-z0-9_]*\z/.match?(token_env))
          raise UserError, "Registry token setting must name an environment variable"
        end

        @origin = origin
        @metadata_url = metadata_url
        @mirrors = mirrors&.map(&:dup)
        @ca_file = ca_file
        @token_env = token_env
      end

      def catalog(name)
        url = metadata_endpoint(name)
        authorization = authorization_for(url)
        Dir.mktmpdir("kitchen-box-metadata-") do |stage|
          file = File.join(stage, "metadata.json")
          RemoteArchive.new(url, ca_file: @ca_file, authorization: authorization).download(file, max_bytes: MAX_METADATA_BYTES)
          metadata = JSON.parse(File.read(file))
          Catalog.for_registry(name, records(metadata, name), ca_file: @ca_file, authorization: authorization)
        end
      rescue JSON::ParserError
        raise UserError, "Invalid JSON in box registry metadata", cause: nil
      rescue SystemCallError, IOError => e
        raise UserError, "Cannot read box registry metadata (#{e.class})", cause: nil
      end

      def fingerprint(box, provider)
        Digest::SHA256.hexdigest(JSON.generate([
          "registry", metadata_endpoint(box.fetch(:name)), box.fetch(:name), box[:version], box[:version_requirement],
          provider, Catalog.host_architecture
        ]))
      end

      private

      def authorization_for(url)
        return unless @token_env

        uri = URI.parse(url)
        raise UserError, "Registry bearer authentication requires HTTPS" unless uri.scheme == "https"

        token = ENV[@token_env]
        unless token&.ascii_only? && %r{\A[A-Za-z0-9._~+/-]+=*\z}.match?(token)
          raise UserError, "The configured registry token environment variable must hold a valid bearer token"
        end

        hostname = uri.hostname
        port = uri.port
        lambda do |request|
          "Bearer #{token}" if request.scheme == "https" && request.hostname.casecmp?(hostname) && request.port == port
        end
      end

      def metadata_endpoint(name)
        url = @metadata_url || box_url(name)
        raise UserError, "Unsupported registry metadata URL" unless RemoteArchive.valid_url?(url)

        url
      end

      def box_url(name)
        raise UserError, "Registry box names must use namespace/name" unless BOX_NAME.match?(name)
        raise UserError, "Box registry must be an HTTP(S) origin" unless RemoteArchive.valid_url?(@origin)

        origin = URI.parse(@origin)
        unless ["", "/"].include?(origin.path) && !origin.query
          raise UserError, "Box registry must be an HTTP(S) origin"
        end

        origin.path = "/api/v1/box/#{name}"
        origin.to_s
      end

      def records(metadata, name)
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
            next unless artifact["architecture"].is_a?(String) && !artifact["architecture"].empty?

            entry = {
              "name" => name, "version" => version["version"], "provider" => artifact["name"],
              "architecture" => artifact["architecture"], "url" => artifact["url"], "checksum_type" => artifact["checksum_type"],
              "sha256" => artifact["checksum"], "bytes" => artifact["bytes"]
            }
            entry["mirrors"] = @mirrors if @mirrors
            entry
          end
        end
      end
    end
  end
end
