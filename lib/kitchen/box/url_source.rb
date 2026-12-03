# Copyright 2026 Dan Webb
# SPDX-License-Identifier: Apache-2.0

require "fileutils" unless defined?(FileUtils)
require "tmpdir" unless defined?(Dir.mktmpdir)
require_relative "catalog"

module Kitchen
  module Box
    # Adapts an explicitly configured URL to the shared archive cache.
    class UrlSource
      attr_reader :fingerprint

      def initialize(config, platform, provider, ca_file: nil)
        architecture = Catalog.host_architecture
        version = config[:box_version]
        @url = config[:box_url]
        @url = expand_template(config, platform, provider, architecture) if @url.nil?
        raise UserError, "Unsupported remote box URL" unless RemoteArchive.valid_url?(@url)

        @bytes = config[:box_bytes]
        unless @bytes.nil? || (@bytes.is_a?(Integer) && @bytes > 0)
          raise UserError, "driver.box_bytes must be a positive integer"
        end

        checksum = config[:box_sha256]
        unless checksum.nil? || (checksum.is_a?(String) && /\A[0-9a-f]{64}\z/i.match?(checksum))
          raise UserError, "driver.box_sha256 must be a 64-character SHA-256 digest"
        end

        @checksum = checksum&.downcase
        @ca_file = ca_file
        @identity = { "name" => platform, "version" => version.to_s, "provider" => provider,
                      "architecture" => architecture, "bytes" => @bytes }
        @fingerprint = Digest::SHA256.hexdigest(JSON.generate([@url, @checksum, @bytes]))
      end

      def directory
        nil
      end

      def with_entry(saved_digest)
        if (digest = @checksum || saved_digest)
          yield @identity.merge("sha256" => digest)
        else
          Dir.mktmpdir("kitchen-remote-box-") do |directory|
            @staged = File.join(directory, "archive.box")
            download(@staged)
            yield @identity.merge("sha256" => Digest::SHA256.file(@staged).hexdigest)
          ensure
            @staged = nil
          end
        end
      rescue SystemCallError, IOError => e
        raise UserError, "Cannot stage remote box (#{e.class})"
      end

      def archive_matches?(entry, path)
        File.file?(path) && !File.symlink?(path) && (!@bytes || File.size(path) == @bytes) &&
          Digest::SHA256.file(path).hexdigest == entry.fetch("sha256")
      end

      def stage_verified_archive(entry, destination, mismatch:)
        @staged ? FileUtils.copy_file(@staged, destination) : download(destination)
        raise UserError, mismatch unless archive_matches?(entry, destination)
      end

      private

      def download(path)
        RemoteArchive.new(@url, ca_file: @ca_file).download(path, bytes: @bytes)
        raise UserError, "Remote box archive is empty" if File.empty?(path)
      end

      def expand_template(config, platform, provider, architecture)
        template = config[:box_url_template]
        raise UserError, "driver.box_url_template must be a string" unless template.is_a?(String)

        values = {
          "server" => config[:box_server], "namespace" => config[:box_namespace], "platform" => platform,
          "version" => config[:box_version], "provider" => provider, "arch" => architecture
        }
        template.gsub(/%\{([^}]+)\}/) do
          key = Regexp.last_match(1)
          raise UserError, "Unknown driver.box_url_template placeholder: #{key}" unless values.key?(key)

          value = values.fetch(key)
          unless value.is_a?(String) && !value.empty?
            raise UserError, "Missing value for driver.box_url_template placeholder: #{key}"
          end

          key == "server" ? value.sub(%r{/+\z}, "") : URI.encode_www_form_component(value).gsub("+", "%20")
        end
      end
    end
  end
end
