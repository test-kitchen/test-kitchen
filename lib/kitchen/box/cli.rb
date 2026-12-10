# Copyright 2026 Dan Webb
# SPDX-License-Identifier: Apache-2.0

require "thor" unless defined?(Thor)
require "tmpdir" unless defined?(Dir.mktmpdir)
require_relative "catalog"
require_relative "cache"
require_relative "registry"
require_relative "../redaction"

module Kitchen
  module Box
    class CLI < Thor
      class_option :manifest, type: :string, desc: "Path to the box manifest (or KITCHEN_BOX_MANIFEST)"
      class_option :name, type: :string, desc: "Filter by exact box name"
      class_option :version, type: :string, desc: "Filter by exact box version"
      class_option :provider, type: :string, desc: "Filter by provider"
      class_option :architecture, type: :string, desc: "Filter by architecture"
      class_option :json, type: :boolean, aliases: "-j", desc: "Print JSON"

      def self.exit_on_failure?
        true
      end

      desc "list", "List boxes from the manifest"
      def list
        entries = selected_entries(catalog).map do |entry|
          entry.key?("url") ? entry.merge(remote_location(entry).transform_keys(&:to_s)) : entry
        end
        if options[:json]
          puts JSON.pretty_generate(entries)
        else
          rows = entries.map { |entry| entry.values_at(*Catalog::IDENTITY) + [entry["file"] || [entry["url"], *entry["mirrors"]].join(", "), entry["bytes"]] }
          print_table([%w{Name Version Provider Architecture Source Bytes}, *rows])
        end
      end

      desc "doctor", "Check local archives and optionally verify remote archives"
      option :checksum, type: :boolean, desc: "Verify SHA-256, downloading selected remote archives"
      option :ca_file, type: :string, desc: "Additional CA certificates for HTTPS downloads (PEM or DER)"
      def doctor
        source = catalog
        entries = selected_entries(source)
        raise UserError, "No boxes match the selected filters" if entries.empty?

        results = entries.map { |entry| check_entry(source, entry) }
        if options[:json]
          puts JSON.pretty_generate(results.map { |entry| Redaction.current.structure(entry) })
        else
          results.each do |entry|
            status = entry[:error] ? "FAIL" : entry[:status] || "OK"
            location = entry[:file] || entry[:verified_url] || [entry[:url], *entry[:mirrors]].join(", ")
            detail = entry[:error] && "  #{entry[:error]}"
            puts "#{status}  #{Redaction.current.text("#{location}#{detail}")}"
          end
        end
        exit 1 if results.any? { |entry| entry[:error] }
      end

      desc "outdated", "Compare an exact box version with the newest compatible version"
      option :requirement, type: :string, default: ">= 0", desc: "Compatible version range"
      option :registry, type: :string, desc: "Vagrant-compatible registry origin"
      option :metadata_url, type: :string, desc: "Explicit Vagrant box metadata URL"
      option :registry_token_env, type: :string, desc: "Environment variable holding a registry bearer token"
      option :ca_file, type: :string, desc: "Additional CA certificates for HTTPS downloads (PEM or DER)"
      def outdated
        _, _, result = update_selection
        print_update(result)
      end

      desc "update", "Cache the newest compatible archive when it is newer than the supplied version"
      option :requirement, type: :string, default: ">= 0", desc: "Compatible version range"
      option :registry, type: :string, desc: "Vagrant-compatible registry origin"
      option :metadata_url, type: :string, desc: "Explicit Vagrant box metadata URL"
      option :registry_token_env, type: :string, desc: "Environment variable holding a registry bearer token"
      option :archive_mirrors, type: :array, desc: "Ordered fallback archive URLs for a registry selection"
      option :ca_file, type: :string, desc: "Additional CA certificates for HTTPS downloads (PEM or DER)"
      option :cache, type: :string, desc: "Cache directory (or KITCHEN_BOX_CACHE)"
      def update
        source, entry, result = update_selection
        if result.fetch(:outdated)
          Cache.new(options[:cache]).prefetch(source, entry)
          result[:cached] = true
        end
        print_update(result)
      end

      desc "prune", "Preview or remove unused archives from the local cache"
      option :dry_run, type: :boolean, desc: "Preview without changing the cache"
      option :apply, type: :boolean, desc: "Remove unused archives matching the filters"
      option :cache, type: :string, desc: "Cache directory (or KITCHEN_BOX_CACHE)"
      def prune
        if !!options[:dry_run] == !!options[:apply]
          raise UserError, "Choose exactly one of --dry-run or --apply"
        end

        cache = Cache.new(options[:cache])
        if options[:apply]
          print_pruned(cache, cache.prune(manifest: manifest_path, **filters))
          return
        end

        plan = cache.prune_plan(manifest: manifest_path, **filters)
        if options[:json]
          puts JSON.pretty_generate(plan.merge(cache: cache.root, dry_run: true))
        else
          puts "Dry run for #{cache.root}"
          plan.fetch(:removable).each { |row| puts "Would remove  #{box_label(row)}  (#{row.fetch(:bytes)} bytes)\n              #{row.fetch(:path)}" }
          plan.fetch(:protected).each { |row| puts "Keep          #{box_label(row)}  (#{row.fetch(:reason)})" }
          bytes = plan.fetch(:reclaimable_bytes)
          puts "#{plan.fetch(:removable).size} archive(s), #{bytes} bytes reclaimable (#{format("%.2f", bytes.fdiv(1024**2))} MiB)"
        end
      end

      desc "remove SHA256", "Remove one unused archive from the local cache"
      option :cache, type: :string, desc: "Cache directory (or KITCHEN_BOX_CACHE)"
      def remove(sha256)
        cache = Cache.new(options[:cache])
        print_pruned(cache, cache.prune(sha256: sha256, manifest: manifest_path, **filters))
      end

      desc "cached", "List locally cached boxes and their catalogue identities"
      option :cache, type: :string, desc: "Cache directory (or KITCHEN_BOX_CACHE)"
      def cached
        cache = Cache.new(options[:cache])
        entries = cache.inventory(**filters)
        if options[:json]
          puts JSON.pretty_generate(entries)
        else
          rows = entries.map { |entry| entry.values_at(:name, :version, :provider, :architecture, :sha256, :bytes) }
          print_table([%w{Name Version Provider Architecture SHA-256 Bytes}, *rows])
        end
      end

      desc "repackage SHA256 OUTPUT", "Publish a verified copy of a cached box archive"
      option :cache, type: :string, desc: "Cache directory (or KITCHEN_BOX_CACHE)"
      def repackage(sha256, output)
        destination = Cache.new(options[:cache]).repackage(sha256, output)
        puts(options[:json] ? JSON.pretty_generate(path: destination, sha256: sha256) : "Repackaged box at #{destination}")
      end

      private

      def print_pruned(cache, result)
        if options[:json]
          puts JSON.pretty_generate(result.merge(cache: cache.root, dry_run: false))
        else
          result.fetch(:removed).each { |row| puts "Removed  #{box_label(row)}" }
          result.fetch(:protected).each { |row| puts "Keep     #{box_label(row)}  (#{row.fetch(:reason)})" }
          puts "Reclaimed #{result.fetch(:reclaimed_bytes)} bytes."
        end
      end

      def update_selection
        current = options[:version]
        parsed_current = Catalog.parse_version(current)
        raise UserError, "Specify a comparable current box version with --version" unless parsed_current

        source = update_catalog
        architecture = options[:architecture] || Catalog.host_architecture
        entry = source.find_compatible(name: options[:name], provider: options[:provider],
          architecture: architecture, requirement: options[:requirement])
        newest = entry.fetch("version")
        result = { name: entry.fetch("name"), provider: entry.fetch("provider"), architecture: architecture,
                   current_version: current, latest_version: newest, outdated: Catalog.parse_version(newest) > parsed_current }
        [source, entry, result]
      end

      def update_catalog
        sources = options.values_at(:manifest, :registry, :metadata_url).compact
        raise UserError, "Choose one of --manifest, --registry or --metadata-url" if sources.size > 1

        unless options[:registry] || options[:metadata_url]
          raise UserError, "Set --registry or --metadata-url to use --archive-mirrors" if options[:archive_mirrors]
          raise UserError, "Set --registry or --metadata-url to use --registry-token-env" if options[:registry_token_env]

          return catalog
        end

        name = options[:name]
        unless name.is_a?(String) && !name.empty? && options[:provider].is_a?(String) && !options[:provider].empty?
          raise UserError, "Specify --name and --provider for a registry box"
        end

        Registry.new(options[:registry], metadata_url: options[:metadata_url], mirrors: options[:archive_mirrors],
          ca_file: options[:ca_file], token_env: options[:registry_token_env]).catalog(name)
      end

      def print_update(result)
        if options[:json]
          puts JSON.pretty_generate(result)
        elsif result[:cached]
          puts "Cached #{result.fetch(:name)} #{result.fetch(:latest_version)} for future instances."
        elsif result.fetch(:outdated)
          puts "#{result.fetch(:name)} #{result.fetch(:current_version)} has a compatible update to #{result.fetch(:latest_version)}."
        else
          puts "#{result.fetch(:name)} #{result.fetch(:current_version)} has no newer compatible version (latest match: #{result.fetch(:latest_version)})."
        end
      end

      def catalog
        Catalog.new(manifest_path, ca_file: options[:ca_file])
      end

      def manifest_path
        options[:manifest] || ENV[Catalog::ENV_KEY]
      end

      def selected_entries(source)
        source.entries(**filters)
      end

      def filters
        { name: options[:name], version: options[:version], provider: options[:provider], architecture: options[:architecture] }.compact
      end

      def box_label(row)
        "#{row[:name]} #{row[:version]} (#{row[:provider]}/#{row[:architecture]})"
      end

      def check_entry(source, entry)
        location = entry.key?("url") ? remote_location(entry) : { file: entry.fetch("file") }
        if entry.key?("url")
          return location.merge(status: "SKIP (use --checksum)", checksum_verified: false) unless options[:checksum]

          verified_url = Dir.mktmpdir("kitchen-box-doctor-") do |directory|
            archive = File.join(directory, "archive.box")
            source.stage_verified_archive(entry, archive, mismatch: "SHA-256 or size mismatch for remote box")
          end
          location[:verified_url] = display_url(verified_url) if entry.key?("mirrors")
          return location.merge(checksum_verified: true)
        end

        path = source.verify(entry, checksum: options[:checksum])
        location.merge(path: path, checksum_verified: !!options[:checksum])
      rescue UserError => e
        location.merge(error: e.message)
      end

      def remote_location(entry)
        result = { url: display_url(entry.fetch("url")) }
        result[:mirrors] = entry.fetch("mirrors").map { |url| display_url(url) } if entry.key?("mirrors")
        result
      end

      def display_url(url)
        URI.parse(url).tap { |uri| uri.query = nil }.to_s
      end
    end
  end
end
