# Copyright 2026 Dan Webb
# SPDX-License-Identifier: Apache-2.0

require "digest" unless defined?(Digest)
require "json" unless defined?(JSON)
require "rbconfig" unless defined?(RbConfig)
require "rubygems" unless defined?(Gem::Requirement)
require "kitchen/errors"
require_relative "remote_archive"

module Kitchen
  module Box
    class Catalog
      IDENTITY = %w{name version provider architecture}.freeze
      FIELDS = (IDENTITY + %w{file bytes sha256 url mirrors checksum_type}).freeze
      ENV_KEY = "KITCHEN_BOX_MANIFEST".freeze

      attr_reader :directory

      def self.host_architecture
        case RbConfig::CONFIG.fetch("host_cpu")
        when "aarch64", "arm64" then "arm64"
        when "x86_64", "amd64" then "amd64"
        else RbConfig::CONFIG.fetch("host_cpu")
        end
      end

      def self.parse_version(value)
        return unless value.is_a?(String) && !value.strip.empty? && Gem::Version.correct?(value)

        Gem::Version.new(value)
      end

      def self.for_registry(name, records, ca_file: nil, authorization: nil)
        new("registry metadata for #{name}", remote_records: records, ca_file: ca_file, authorization: authorization)
      end

      def self.valid_mirrors?(mirrors)
        mirrors.is_a?(Array) && !mirrors.empty? && mirrors.all? { |url| RemoteArchive.valid_url?(url) }
      end

      def initialize(manifest, remote_records: nil, ca_file: nil, authorization: nil)
        raise UserError, "Specify a box manifest with --manifest or #{ENV_KEY}" if manifest.to_s.empty?

        @remote = !remote_records.nil?
        @ca_file = ca_file
        @authorization = authorization
        if @remote
          @manifest = manifest
          records = remote_records
        else
          @manifest = File.realpath(manifest)
          @directory = File.dirname(@manifest)
          records = JSON.parse(File.read(@manifest))
        end
        raise UserError, "Box manifest must contain an array: #{@manifest}" unless records.is_a?(Array)

        @entries = records.map.with_index(1) { |record, index| parse_entry(record, index) }
        keys = @entries.map { |entry| entry.values_at(*IDENTITY) }
        raise UserError, "Duplicate name, version, provider and architecture in #{@manifest}" unless keys.uniq.size == keys.size
      rescue JSON::ParserError
        raise UserError, "Cannot read box manifest #{manifest}: invalid JSON", cause: nil
      rescue SystemCallError, IOError => e
        raise UserError, "Cannot read box manifest #{manifest}: #{e.message}"
      end

      def entries(name: nil, version: nil, provider: nil, architecture: nil)
        filters = { "name" => name, "version" => version, "provider" => provider, "architecture" => architecture }.compact
        @entries.select { |entry| filters.all? { |key, value| entry[key] == value } }
      end

      def resolve(name:, version:, provider:, architecture: self.class.host_architecture)
        verify(find(name: name, version: version, provider: provider, architecture: architecture), checksum: true)
      end

      def find(name:, version:, provider:, architecture: self.class.host_architecture)
        unless [name, version, provider, architecture].all? { |value| value.is_a?(String) && !value.empty? }
          raise UserError, "Box resolution requires a name, exact version, provider and architecture"
        end

        entry = entries(name: name, version: version, provider: provider, architecture: architecture).first
        unless entry
          raise UserError, "No box matches #{name} #{version} (#{provider}/#{architecture}) in #{@manifest}"
        end

        selected_entry(entry)
      end

      def find_compatible(name:, requirement:, provider:, architecture: self.class.host_architecture, digest: nil)
        unless [name, provider, architecture].all? { |value| value.is_a?(String) && !value.empty? }
          raise UserError, "Box resolution requires a name, provider and architecture"
        end
        unless requirement.is_a?(String) && !requirement.strip.empty?
          raise UserError, "Box version requirement must be a nonempty string"
        end

        constraints = Gem::Requirement.new(*requirement.split(",", -1).map(&:strip))
        compatible = entries(name: name, provider: provider, architecture: architecture).filter_map do |entry|
          raw_version = entry.fetch("version")
          version = self.class.parse_version(raw_version)
          next unless version
          next if digest && entry.fetch("sha256") != digest

          next if version.prerelease? && !constraints.prerelease?
          next unless constraints.satisfied_by?(version)

          [version, raw_version, entry]
        end
        selected = compatible.max_by { |version, raw_version, _| [version, raw_version] }
        return selected_entry(selected.last) if selected

        raise UserError, "No box matches #{name} #{requirement} (#{provider}/#{architecture}) in #{@manifest}"
      rescue Gem::Requirement::BadRequirementError
        raise UserError, "Invalid box version requirement: #{requirement.inspect}"
      end

      def verify(entry, checksum: false)
        raise UserError, "A remote box must be downloaded before it can be used as a local archive" if entry.key?("url")

        path = File.realpath(File.join(directory, entry.fetch("file")))
        unless path.start_with?("#{directory.delete_suffix(File::SEPARATOR)}#{File::SEPARATOR}") && File.file?(path) && File.readable?(path)
          raise UserError, "Box must be a regular file inside the manifest directory: #{entry.fetch("file")}"
        end
        raise UserError, "Size mismatch for #{path}" unless File.size(path) == entry.fetch("bytes")
        if checksum && Digest::SHA256.file(path).hexdigest != entry.fetch("sha256")
          raise UserError, "SHA-256 mismatch for #{path}"
        end

        path
      rescue SystemCallError, IOError => e
        raise UserError, "Cannot read box #{entry.fetch("file")}: #{e.message}"
      end

      def archive_matches?(entry, path)
        File.file?(path) && !File.symlink?(path) && (!entry["bytes"] || File.size(path) == entry["bytes"]) &&
          File.size(path) > 0 && Digest::SHA256.file(path).hexdigest == entry.fetch("sha256")
      end

      def stage_verified_archive(entry, destination, mismatch:)
        if entry.key?("url")
          stage_remote_archive(entry, destination, mismatch)
        else
          File.copy_stream(verify(entry), destination)
          raise UserError, mismatch unless archive_matches?(entry, destination)
        end
      end

      private

      def stage_remote_archive(entry, destination, mismatch)
        urls = [entry.fetch("url"), *entry["mirrors"]]
        failures = []
        urls.each.with_index(1) do |url, index|
          RemoteArchive.new(url, ca_file: @ca_file, authorization: @authorization).download(destination, bytes: entry["bytes"])
          return url if archive_matches?(entry, destination)

          raise UserError, mismatch
        rescue UserError => e
          raise if urls.one?

          failures << "source #{index}: #{e.message}"
        end
        raise UserError, "No box archive source succeeded (#{failures.join("; ")})"
      end

      def parse_entry(record, index)
        unless record.is_a?(Hash) && IDENTITY.all? { |key| record[key].is_a?(String) && !record[key].empty? } &&
            (@remote || valid_pins?(record))
          raise UserError, "Invalid box manifest entry #{index} in #{@manifest}"
        end

        entry = record.slice(*FIELDS)
        entry.delete("url") if entry.key?("file")
        entry["mirrors"]&.each(&:freeze)
        entry["sha256"] = entry["sha256"].downcase if entry["sha256"].is_a?(String)
        entry.transform_values(&:freeze).freeze
      end

      def selected_entry(entry)
        return entry unless @remote

        unless entry["checksum_type"] == "sha256" && valid_pins?(entry)
          raise UserError, "Registry archive requires a valid URL, SHA-256 checksum and optional positive byte count"
        end

        entry
      end

      def valid_pins?(record)
        record["sha256"].is_a?(String) && /\A[0-9a-f]{64}\z/i.match?(record["sha256"]) &&
          valid_size?(record) && valid_archive?(record)
      end

      def valid_size?(record)
        bytes = record["bytes"]
        (@remote && bytes.nil?) || (bytes.is_a?(Integer) && bytes > 0)
      end

      def valid_archive?(record)
        if record.key?("file")
          return false if @remote || record.key?("mirrors")

          record["file"].is_a?(String) && record["file"].match?(%r{\A[^/\\:\x00]+\.box\z})
        else
          RemoteArchive.valid_url?(record["url"]) && valid_mirrors?(record)
        end
      end

      def valid_mirrors?(record)
        return true unless record.key?("mirrors")

        self.class.valid_mirrors?(record["mirrors"])
      end
    end
  end
end
