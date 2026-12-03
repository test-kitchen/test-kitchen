# Copyright 2026 Dan Webb
# SPDX-License-Identifier: Apache-2.0

require "digest" unless defined?(Digest::SHA256)
require "fileutils" unless defined?(FileUtils)
require "json" unless defined?(JSON)
require "tmpdir" unless defined?(Dir.mktmpdir)
require "securerandom" unless defined?(SecureRandom)
require "kitchen/errors"
require_relative "catalog"

module Kitchen
  module Box
    # Stores verified archive copies. Drivers keep a lease until destroy, including
    # after partial creation, so a prune plan can account for in-flight work.
    class Cache
      ENV_KEY = "KITCHEN_BOX_CACHE".freeze
      DIGEST = /\A[0-9a-f]{64}\z/
      TOKEN = /\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/

      attr_reader :root

      def initialize(path = nil)
        @root = File.expand_path(path || ENV[ENV_KEY] || "~/.cache/test-kitchen/boxes")
      end

      def validate_root
        path = root
        path = File.dirname(path) until existing_directory?(path, allow_symlink: path != root)
      rescue SystemCallError, IOError
        raise UserError, "Invalid box cache directory: #{root}"
      end

      def validate_destination(catalog, entry)
        directory = entry_path(entry.fetch("sha256"))
        validate_location(directory, catalog.directory)
        [root, directory, File.join(directory, "leases")].each { |path| existing_directory?(path) }
      rescue SystemCallError, IOError => e
        raise UserError, "Cannot inspect box cache destination in #{root}: #{e.message}"
      end

      def fetch(catalog, entry, token)
        validate_token(token)
        store(catalog, entry, token)
      end

      def prefetch(catalog, entry)
        store(catalog, entry)
      end

      def store(catalog, entry, token = nil)
        digest = entry.fetch("sha256")
        directory = entry_path(digest)
        validate_location(directory, catalog.directory)
        FileUtils.mkdir_p(root, mode: 0o700)
        create_directory(directory)

        with_lock(directory) do
          leases = File.join(directory, "leases")
          create_directory(leases)
          archive = File.join(directory, "archive.box")
          if catalog.archive_matches?(entry, archive)
            remember_identity(directory, entry)
          else
            populate(directory, catalog, entry)
          end
          create_lease(File.join(leases, token)) if token
          archive
        end
      rescue SystemCallError, IOError => e
        raise UserError, "Cannot cache box in #{root}: #{e.message}"
      end

      private :store

      def verified_leased_archive(digest, token)
        validate_root
        validate_token(token)
        directory = entry_path(digest)
        return unless existing_directory?(directory)

        lock = File.join(directory, "lock")
        leases = File.join(directory, "leases")
        archive = File.join(directory, "archive.box")
        return unless regular_file?(lock)

        File.open(lock, "rb") do |file|
          file.flock(File::LOCK_SH)
          next unless same_cache_entry?(directory, file, lock) && existing_directory?(leases)
          next unless regular_file?(File.join(leases, token)) && regular_file?(archive)
          next unless File.size(archive) > 0 && Digest::SHA256.file(archive).hexdigest == digest

          archive
        end
      rescue Errno::ENOENT
        nil
      rescue SystemCallError, IOError => e
        raise UserError, "Cannot check cached box lease (#{e.class})"
      end

      def release(digest, token)
        validate_token(token)
        directory = entry_path(digest)
        raise UserError, "Invalid box cache directory: #{root}" if File.symlink?(root)
        return unless existing_directory?(directory)

        leases = File.join(directory, "leases")
        return unless existing_directory?(leases)

        with_lock(directory, create: false) do
          remove_lease(File.join(leases, token))
        end
      rescue SystemCallError, IOError => e
        raise UserError, "Cannot release cached box in #{root}: #{e.message}"
      end

      def prune_plan(sha256: nil, manifest: nil, **filters)
        validate_cleanup_location(manifest) unless manifest.to_s.empty?
        entry_path(sha256) if sha256
        return { removable: [], protected: [], reclaimable_bytes: 0 } unless File.directory?(root) && !File.symlink?(root)

        removable = []
        protected = []
        Dir.children(root).sort.each do |digest|
          next unless DIGEST.match?(digest) && (!sha256 || digest == sha256)

          rows, reason = inspect_or_remove_entry(digest, filters)
          next unless rows

          candidate = rows.first

          if reason
            protected << candidate.merge(reason: reason)
          else
            removable << candidate
          end
        end
        { removable: removable, protected: protected, reclaimable_bytes: removable.sum { |row| row.fetch(:bytes) } }
      rescue SystemCallError, IOError => e
        raise UserError, "Cannot inspect box cache #{root}: #{e.message}"
      end

      def prune(sha256: nil, manifest: nil, **filters)
        plan = prune_plan(sha256: sha256, manifest: manifest, **filters)
        removed = []
        protected = plan.fetch(:protected)
        plan.fetch(:removable).each do |candidate|
          rows, reason = inspect_or_remove_entry(candidate.fetch(:sha256), filters, remove: true)
          next unless rows

          row = rows.first

          if reason
            protected << row.merge(reason: reason)
          else
            removed << row
          end
        end
        { removed: removed, protected: protected, reclaimed_bytes: removed.sum { |row| row.fetch(:bytes) } }
      rescue SystemCallError, IOError => e
        raise UserError, "Cannot prune box cache #{root}: #{e.message}"
      end

      def inventory(**filters)
        return [] unless File.directory?(root) && !File.symlink?(root)

        Dir.children(root).sort.flat_map do |digest|
          next [] unless DIGEST.match?(digest)

          inspect_or_remove_entry(digest, filters)&.first || []
        end
      rescue SystemCallError, IOError => e
        raise UserError, "Cannot list box cache #{root}: #{e.message}"
      end

      def repackage(digest, output)
        directory = entry_path(digest)
        output_directory = File.realpath(File.dirname(output))
        output_stat = File.stat(output_directory)
        destination = File.join(output_directory, File.basename(output))
        if File.symlink?(root) || within_directory?(output_directory, physical_path(root))
          raise UserError, "Repackaged archive must be outside the box cache"
        end
        raise UserError, "Package already exists: #{destination}" if File.exist?(destination) || File.symlink?(destination)

        archive = File.join(directory, "archive.box")
        lock = File.join(directory, "lock")
        unless existing_directory?(directory) && regular_file?(lock) && regular_file?(archive)
          raise UserError, "No cached archive for #{digest}"
        end

        File.open(lock, "rb") do |file|
          file.flock(File::LOCK_SH)
          unless same_cache_entry?(directory, file, lock) && regular_file?(archive)
            raise UserError, "No cached archive for #{digest}"
          end

          Dir.mktmpdir(".kitchen-repackage-", output_directory) do |stage|
            copy = File.join(stage, "archive.box")
            File.open(copy, File::WRONLY | File::CREAT | File::EXCL, 0o600) do |target|
              File.copy_stream(archive, target)
            end
            raise UserError, "SHA-256 mismatch for cached archive #{digest}" unless Digest::SHA256.file(copy).hexdigest == digest

            current_stat = File.stat(output_directory)
            if output_stat.dev != current_stat.dev || output_stat.ino != current_stat.ino ||
                within_directory?(File.realpath(output_directory), physical_path(root))
              raise UserError, "Repackage output directory changed before publication"
            end

            File.link(copy, destination)
          end
        end
        destination
      rescue Errno::EEXIST
        raise UserError, "Package already exists: #{destination}"
      rescue SystemCallError, IOError => e
        raise UserError, "Cannot repackage box #{digest}: #{e.message}"
      end

      private

      def validate_location(directory, source_directory)
        validate_root
        return unless source_directory

        actual_root = physical_path(root)
        destination = physical_path(directory)
        if within_directory?(actual_root, source_directory) || within_directory?(destination, source_directory) ||
            within_directory?(source_directory, destination)
          raise UserError, "Keep the local box cache outside the manifest directory"
        end
      end

      def validate_cleanup_location(manifest)
        validate_location(root, manifest_directory(manifest))
      end

      def manifest_directory(manifest)
        File.dirname(File.realpath(manifest))
      rescue Errno::ENOENT
        physical_path(File.dirname(manifest))
      end

      def physical_path(path)
        parent = path
        parent = File.dirname(parent) until File.exist?(parent)
        File.join(File.realpath(parent), path.delete_prefix(parent).sub(%r{\A/}, ""))
      end

      def within_directory?(path, directory)
        loop do
          return true if File.identical?(path, directory)

          parent = File.dirname(path)
          return false if parent == path

          path = parent
        end
      end

      def validate_token(token)
        raise UserError, "Invalid box cache lease ID" unless TOKEN.match?(token.to_s)
      end

      def entry_path(digest)
        raise UserError, "Invalid box cache digest" unless DIGEST.match?(digest.to_s)

        File.join(root, digest)
      end

      def create_directory(path)
        Dir.mkdir(path, 0o700)
      rescue Errno::EEXIST
        existing_directory?(path)
      end

      def existing_directory?(path, allow_symlink: false)
        stat = File.lstat(path)
        unless stat.directory? || (allow_symlink && stat.symlink? && File.directory?(path))
          raise UserError, "Invalid box cache directory: #{path}"
        end

        true
      rescue Errno::ENOENT
        false
      end

      def create_lease(path)
        raise UserError, "Invalid box cache lease: #{path}" if File.symlink?(path)

        File.open(path, File::WRONLY | File::CREAT | File::EXCL, 0o600) {}
      rescue Errno::EEXIST
        raise UserError, "Invalid box cache lease: #{path}" unless regular_file?(path)
      end

      def remove_lease(path)
        File.unlink(path)
      rescue Errno::ENOENT
        nil
      end

      def with_lock(directory, create: true)
        lock = File.join(directory, "lock")
        raise UserError, "Invalid box cache lock: #{lock}" if File.symlink?(lock)

        flags = create ? File::RDWR | File::CREAT : File::RDWR
        File.open(lock, flags, 0o600) do |file|
          file.flock(File::LOCK_EX)
          yield
        end
      end

      def same_cache_entry?(directory, file, lock)
        !File.symlink?(root) && !File.symlink?(directory) && File.identical?(file, lock)
      end

      def regular_file?(path)
        File.file?(path) && !File.symlink?(path)
      end

      def populate(directory, catalog, entry)
        Dir.mktmpdir("download-", directory) do |staging|
          archive = File.join(staging, "archive.box")
          catalog.stage_verified_archive(entry, archive,
            mismatch: "SHA-256 or size mismatch while caching #{entry.values_at(*Catalog::IDENTITY).join(" ")}")

          remember_identity(directory, entry)
          File.rename(archive, File.join(directory, "archive.box"))
        end
      end

      def remember_identity(directory, entry)
        digest = entry.fetch("sha256")
        metadata = File.join(directory, "metadata.json")
        identities = cached_identities(metadata, digest)
        identity = entry.slice(*Catalog::IDENTITY)
        return if identities.include?(identity)

        Dir.mktmpdir("metadata-", directory) do |staging|
          update = File.join(staging, "metadata.json")
          File.write(update, JSON.generate(sha256: digest, identities: identities + [identity]))
          File.rename(update, metadata)
        end
      end

      def cached_identities(path, digest)
        return [] unless regular_file?(path)

        metadata = JSON.parse(File.read(path))
        return [] unless metadata.is_a?(Hash) && metadata["sha256"] == digest

        identities = metadata.fetch("identities") { [metadata.slice(*Catalog::IDENTITY)] }
        return [] unless identities.is_a?(Array)

        identities.select { |identity| identity.is_a?(Hash) && Catalog::IDENTITY.all? { |key| identity[key].is_a?(String) } }
      rescue JSON::ParserError
        []
      end

      def inspect_or_remove_entry(digest, filters, remove: false)
        directory = entry_path(digest)
        archive = File.join(directory, "archive.box")
        metadata = File.join(directory, "metadata.json")
        lock = File.join(directory, "lock")
        return unless File.directory?(directory) && !File.symlink?(directory) &&
          [archive, metadata, lock].all? { |path| regular_file?(path) }

        File.open(lock, "rb") do |file|
          lock_mode = remove ? File::LOCK_EX : File::LOCK_SH
          locked = file.flock(lock_mode | File::LOCK_NB)
          identities = cached_identities(metadata, digest)
          matching = identities.select { |identity| filters.all? { |key, value| identity[key.to_s] == value } }
          next if matching.empty?

          stat = File.stat(archive)
          rows = matching.map do |entry|
            { sha256: digest, name: entry["name"], version: entry["version"],
              provider: entry["provider"], architecture: entry["architecture"], path: archive, bytes: stat.size }
          end
          leases = File.join(directory, "leases")
          reason = if !locked
                     "cache operation in progress"
                   elsif !File.directory?(leases) || File.symlink?(leases)
                     "lease directory unavailable"
                   elsif !Dir.empty?(leases)
                     "in use by a Kitchen instance"
                   elsif stat.nlink > 1
                     "archive has another hard link"
                   elsif matching.size != identities.size
                     "archive has another identity outside the filters"
                   end
          if remove && !reason
            next unless same_cache_entry?(directory, file, lock)

            # Keep the entry directory and lock inode for concurrent cache writers.
            File.unlink(archive)
          end
          [rows, reason]
        end
      rescue Errno::ENOENT
        nil
      end
    end
  end
end
