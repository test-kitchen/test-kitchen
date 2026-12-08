# Copyright 2026 Dan Webb
# SPDX-License-Identifier: Apache-2.0

require_relative "catalog"
require_relative "cache"
require_relative "url_source"
require_relative "registry"

module Kitchen
  module Box
    module Source
      private

      BOX_SOURCE_CHANGED = "Run kitchen destroy before changing the cached box or cache location for this instance".freeze
      private_constant :BOX_SOURCE_CHANGED

      def box_configured?
        !config[:box].nil? || !config[:box_url].nil? || !config[:box_url_template].nil?
      end

      def validate_remote_box_source(provider)
        return false unless remote_box_source(provider)

        Cache.new(config[:box_cache]).validate_root
        true
      rescue UserError => e
        raise ActionFailed, e.message
      end

      def box_source(provider, state, &checkpoint)
        if (remote = remote_box_source(provider))
          return remote_box_archive(remote, state, &checkpoint)
        end

        box = config[:box]
        if box.is_a?(String)
          raise ActionFailed, BOX_SOURCE_CHANGED if state.dig(:box_cache_lease, :url_fingerprint)

          return File.expand_path(box, config[:kitchen_root])
        end

        if box.is_a?(Hash) && (registry = registry_for(box))
          return registry_box_archive(registry, box, provider, state, &checkpoint)
        end

        digest = state.dig(:box_cache_lease, :digest)
        source, entry, cache = catalog_box(provider, digest: digest)
        fetch_box(cache, source, entry, state, &checkpoint)
      rescue UserError => e
        raise ActionFailed, e.message
      end

      def remote_box_source(provider)
        if !config[:box_url].nil? && !config[:box].nil?
          raise UserError, "Set either driver.box or driver.box_url"
        end
        return unless config[:box].nil? && (!config[:box_url].nil? || !config[:box_url_template].nil?)

        UrlSource.new(config, instance.platform.name, provider, ca_file: box_download_ca_file)
      end

      def remote_box_archive(source, state, &checkpoint)
        cache = Cache.new(config[:box_cache])
        cache.validate_root
        reference = state[:box_cache_lease]
        check_box_lease!(reference, root: cache.root, url_fingerprint: source.fingerprint) if reference

        source.with_entry(reference && reference[:digest]) do |entry|
          fetch_box(cache, source, entry, state, fingerprint: source.fingerprint, &checkpoint)
        end
      end

      def registry_box_archive(registry, box, provider, state, &checkpoint)
        validate_box_selector!(box)
        cache = Cache.new(config[:box_cache])
        cache.validate_root
        # Share the persisted remote-source key so switching to a direct URL is detected.
        fingerprint = registry.fingerprint(box, provider)
        reference = state[:box_cache_lease]
        if reference
          check_box_lease!(reference, root: cache.root)
          if reference[:url_fingerprint]
            check_box_lease!(reference, url_fingerprint: fingerprint)
            path = cache.verified_leased_archive(reference.fetch(:digest), reference.fetch(:token))
            return path if path
          end
        end

        source = registry.catalog(box.fetch(:name))
        entry = select_catalog_entry(source, box, provider, reference && reference[:digest])
        if reference && !reference[:url_fingerprint]
          check_box_lease!(reference, digest: entry.fetch("sha256"))
          path = cache.fetch(source, entry, reference.fetch(:token))
          reference[:url_fingerprint] = fingerprint
          checkpoint.call
          return path
        end
        fetch_box(cache, source, entry, state, fingerprint: fingerprint, &checkpoint)
      end

      def fetch_box(cache, source, entry, state, fingerprint: nil)
        reference = state[:box_cache_lease]
        if reference
          check_box_lease!(reference, root: cache.root, digest: entry.fetch("sha256"), url_fingerprint: fingerprint)
        end

        unless reference
          cache.validate_destination(source, entry)
          reference = { root: cache.root, digest: entry.fetch("sha256"), token: SecureRandom.uuid }
          reference[:url_fingerprint] = fingerprint if fingerprint
          state[:box_cache_lease] = reference
          yield
        end
        cache.fetch(source, entry, reference.fetch(:token))
      end

      def check_box_lease!(reference, **expected)
        return if expected.all? { |key, value| reference[key] == value }

        raise ActionFailed, BOX_SOURCE_CHANGED
      end

      # Driver doctor checks a catalog selection without acquiring a lease or downloading an archive.
      def validate_catalog_box(provider)
        source, entry, cache = catalog_box(provider)
        cache.validate_destination(source, entry)
        source.verify(entry) if entry.key?("file")
        nil
      rescue UserError => e
        raise ActionFailed, e.message
      end

      def release_box_source(state)
        reference = state[:box_cache_lease]
        return unless reference

        Cache.new(reference.fetch(:root)).release(reference.fetch(:digest), reference.fetch(:token))
        state.delete(:box_cache_lease)
      rescue UserError => e
        raise ActionFailed, e.message
      end

      def catalog_box(provider, digest: nil)
        box = config[:box]
        validate_box_selector!(box)
        registry = registry_for(box)
        source = if registry
                   registry.catalog(box.fetch(:name))
                 else
                   manifest = config[:box_manifest] || ENV[Catalog::ENV_KEY]
                   manifest = File.expand_path(manifest, config[:kitchen_root]) unless manifest.to_s.empty?
                   Catalog.new(manifest, ca_file: box_download_ca_file)
                 end
        entry = select_catalog_entry(source, box, provider, digest)
        [source, entry, Cache.new(config[:box_cache])]
      end

      def registry_for(box)
        if box.key?(:metadata_url) || config[:box_registry]
          Registry.new(config[:box_registry], metadata_url: box[:metadata_url], mirrors: box[:mirrors],
            ca_file: box_download_ca_file, token_env: config[:box_registry_token_env])
        elsif !box[:mirrors].nil?
          raise UserError, "Set box_registry or box.metadata_url to use box.mirrors"
        end
      end

      def box_download_ca_file
        configured = config[:box_download_ca_file]
        return if configured.nil?

        unless configured.is_a?(String) && !configured.strip.empty?
          raise UserError, "driver.box_download_ca_file must be a certificate file path"
        end

        File.expand_path(configured, config[:kitchen_root])
      rescue ArgumentError
        raise UserError, "Invalid file path in driver.box_download_ca_file", cause: nil
      end

      def validate_box_selector!(box)
        unless box.is_a?(Hash) && box[:name].is_a?(String) && !box[:name].empty? &&
            (box.keys & %i{version version_requirement}).size == 1
          raise ActionFailed, "Set driver.box to a local path or a map with name and either an exact version or version_requirement"
        end
      end

      def select_catalog_entry(source, box, provider, digest)
        if box.key?(:version_requirement)
          source.find_compatible(name: box[:name], requirement: box[:version_requirement], provider: provider, digest: digest)
        else
          source.find(name: box[:name], version: box[:version], provider: provider)
        end
      end
    end
  end
end
