# Copyright 2026 Dan Webb
# SPDX-License-Identifier: Apache-2.0

require "openssl" unless defined?(OpenSSL)
require_relative "registry"

module Kitchen
  module Box
    # Publishes one checked export. Drivers retain the archive and its fingerprint
    # until the exact variant can be read back through the public registry.
    class CincBoxes
      BOX_NAME = %r{\A[a-z0-9][a-z0-9._-]{0,79}/[a-z0-9][a-z0-9._-]{0,79}\z}
      VERSION = /\A\d{1,9}\.\d{1,9}\.\d{1,9}\z/
      VARIANT = /\A[a-z0-9][a-z0-9_]{0,79}\z/
      UPLOAD_PATH = %r{\A/api/v2/upload/[a-f0-9]{64}\z}
      MAX_ARCHIVE_BYTES = 32 * 1024**3
      UPLOAD_READ_TIMEOUT = 36 * 60

      def initialize(url:, box:, version:, token:, provider:, architecture:)
        @origin = registry_origin(url)
        unless BOX_NAME.match?(box.to_s) && VERSION.match?(version.to_s)
          raise ActionFailed, "Set driver.publish_box to a namespace/box name and driver.publish_version to an exact numeric version"
        end
        unless VARIANT.match?(provider.to_s) && VARIANT.match?(architecture.to_s)
          raise ActionFailed, "Cinc Boxes requires a provider and architecture"
        end
        unless token.is_a?(String) && token.ascii_only? && token.match?(/\A[!-~]{1,512}\z/)
          raise ActionFailed, "Set KITCHEN_CINC_BOXES_TOKEN to a Cinc Boxes publishing token for the target namespace"
        end

        @box = -box.to_s
        @version = -version.to_s
        @provider = -provider.to_s
        @architecture = -architecture.to_s
        @token = token.dup.freeze
        @box_path = "/api/v2/box/#{@box}"
        @version_path = "#{@box_path}/version/#{@version}"
      end

      def inspect
        "#<#{self.class} #{coordinates.join(" ")}>"
      end

      def coordinates
        [@origin.origin, @box, @version, @provider, @architecture]
      end

      # Cinc Boxes activates all variants of a version together.
      def release_key
        Digest::SHA256.hexdigest([@origin.origin, @box, @version].join("\0"))
      end

      def prepare(resume:)
        namespace, name = @box.split("/")
        request_json(Net::HTTP::Post, "/api/v2/boxes", "prepare the box", box: { username: namespace, name: name })
        release = request_json(Net::HTTP::Post, "#{@box_path}/versions", "prepare the release", version: { version: @version })
        status = release["status"]
        if release["version"] == @version && (status == "unreleased" || (resume && status == "active"))
          variants = release_variants(release)
          if status == "unreleased" && variants.any? && (!resume || variants.length != 1 || !own_variant?(variants.first))
            raise ActionFailed, "Cinc Boxes draft already has a variant. Choose a new publish version."
          end

          return status
        end

        raise ActionFailed, "Cinc Boxes release #{@box} #{@version} must be a draft. Choose a new version for a published release."
      end

      # An earlier release request may have succeeded before its response was lost.
      def publish(archive, active:, checksum:, &progress)
        bytes = File.size(archive)
        validate_fingerprint(checksum, bytes)
        unless active
          upload(archive, bytes, checksum, &progress)
          validate_release_candidate(checksum)
          progress&.call("Upload accepted. Publishing Cinc Boxes release #{@box} #{@version}")
          request_json(Net::HTTP::Put, "#{@version_path}/release", "publish the release")
        end
        verify_release(checksum, bytes)
      rescue SystemCallError, IOError => e
        raise ActionFailed, "Cannot read Cinc Boxes archive (#{e.class})", cause: nil
      end

      def verify_release(checksum, bytes)
        validate_fingerprint(checksum, bytes)
        catalog = Registry.new(@origin.origin).catalog(@box)
        entry = catalog.find(name: @box, version: @version, provider: @provider, architecture: @architecture)
        unless entry["sha256"] == checksum && (!entry["bytes"] || entry["bytes"] == bytes)
          raise ActionFailed, "Published #{@provider} archive differs from the verified export"
        end

        verify_download(registry_url(entry.fetch("url")), checksum, bytes)
        "#{@origin.origin}/api/v1/box/#{@box}"
      rescue UserError => e
        raise ActionFailed, "Cannot resolve published #{@provider} box: #{e.message}", cause: nil
      end

      private

      def registry_origin(value)
        if value.to_s.strip.empty?
          raise ActionFailed, "Please set the publish URL for Cinc Boxes. Vagrant Cloud is no longer supported as a publishing option."
        end

        url = secure_url(value)
        unless ["", "/"].include?(url.path) && url.query.nil?
          raise ActionFailed, "Set the Cinc Boxes publish URL to the HTTPS registry origin"
        end

        url.normalize
      end

      def secure_url(value)
        if RemoteArchive.valid_url?(value)
          url = URI.parse(value)
          return url if url.is_a?(URI::HTTPS)
        end
        raise ActionFailed, "Cinc Boxes requires a valid HTTPS URL without embedded credentials or fragments"
      end

      def registry_url(value)
        url = secure_url(value)
        unless url.hostname.casecmp?(@origin.hostname) && url.port == @origin.port
          raise ActionFailed, "Cinc Boxes returned a URL outside the configured registry"
        end

        url
      end

      def validate_fingerprint(checksum, bytes)
        unless checksum.is_a?(String) && checksum.match?(/\A[a-f0-9]{64}\z/) && bytes.is_a?(Integer) && bytes > 0
          raise ActionFailed, "Cinc Boxes requires a SHA-256 checksum and a positive archive size"
        end
        if bytes > MAX_ARCHIVE_BYTES
          raise ActionFailed, "Cinc Boxes archives cannot exceed 32 GiB"
        end
      end

      def release_variants(release)
        variants = release["providers"]
        return variants if variants.is_a?(Array) && variants.all?(Hash)

        raise ActionFailed, "Cinc Boxes returned an invalid draft variant list"
      end

      def own_variant?(variant)
        variant.values_at("name", "architecture") == [@provider, @architecture]
      end

      def validate_release_candidate(checksum)
        box = request_json(Net::HTTP::Get, @box_path, "check the draft before release")
        release = Array(box["versions"]).find { |entry| entry.is_a?(Hash) && entry["version"] == @version }
        if release && release["status"] == "unreleased"
          variants = release_variants(release)
          variant = variants.first
          if variants.length == 1 && own_variant?(variant) &&
              variant.values_at("checksum_type", "checksum") == ["sha256", checksum]
            return
          end
        end
        raise ActionFailed, "Cinc Boxes draft changed before release. Use a dedicated box version."
      end

      def upload(archive, bytes, checksum, &progress)
        variant = "#{@version_path}/provider/#{@provider}/#{@architecture}"
        request_json(Net::HTTP::Put, variant, "declare the variant",
          provider: { architecture: @architecture, checksum_type: "sha256", checksum: checksum })
        link = request_json(Net::HTTP::Get, "#{variant}/upload", "request an upload URL")
        url = registry_url(link["upload_path"])
        unless UPLOAD_PATH.match?(url.path) && url.query.nil?
          raise ActionFailed, "Cinc Boxes returned an invalid upload URL"
        end

        File.open(archive, "rb") do |file|
          put = Net::HTTP::Put.new(url.request_uri, "Content-Type" => "application/octet-stream")
          put.content_length = bytes
          put.body_stream = file
          progress&.call("Uploading the #{@provider} box to #{@origin.origin} (#{bytes} bytes)")
          request(put, "upload the archive", read_timeout: UPLOAD_READ_TIMEOUT)
        end
      end

      # Hash the read-back incrementally so verification needs no second VM-sized file.
      def verify_download(url, checksum, remaining)
        digest = Digest::SHA256.new
        get = Net::HTTP::Get.new(url.request_uri, "Accept-Encoding" => "identity")
        request(get, "download the published archive") do |response|
          raise ActionFailed, "Unexpected published archive response" unless response.code == "200"

          response.read_body do |chunk|
            remaining -= chunk.bytesize
            raise ActionFailed, "Oversized published archive" if remaining < 0

            digest.update(chunk)
          end
        end
        unless remaining == 0 && digest.hexdigest == checksum
          raise ActionFailed, "Downloaded #{@provider} box differs from the verified export"
        end
      end

      # Only management calls carry the token. The single-use upload grant
      # authorises its own PUT and the consumer reads are public.
      def request_json(method, path, description, **body)
        message = method.new(path, "Accept" => "application/json")
        message["Authorization"] = "Bearer #{@token}"
        unless body.empty?
          message["Content-Type"] = "application/json"
          message.body = JSON.generate(body)
        end
        value = JSON.parse(request(message, description).body.to_s)
        return value if value.is_a?(Hash)

        raise ActionFailed, "Cinc Boxes returned invalid JSON while attempting to #{description}"
      rescue JSON::ParserError
        raise ActionFailed, "Cinc Boxes returned invalid JSON while attempting to #{description}", cause: nil
      end

      def request(message, description, read_timeout: 120, &block)
        http = Net::HTTP.new(@origin.hostname, @origin.port)
        http.use_ssl = true
        http.verify_mode = OpenSSL::SSL::VERIFY_PEER
        http.open_timeout = 15
        http.read_timeout = read_timeout
        http.write_timeout = 120
        http.max_retries = 0
        response = http.request(message, &block)
        return response if response.is_a?(Net::HTTPSuccess)

        raise ActionFailed, "Cinc Boxes could not #{description} (HTTP #{response.code})"
      rescue OpenSSL::SSL::SSLError
        raise ActionFailed, "Cinc Boxes TLS verification failed while attempting to #{description}", cause: nil
      rescue IOError, SystemCallError, SocketError, Timeout::Error, Net::HTTPBadResponse, Net::HTTPHeaderSyntaxError, Net::ProtocolError
        raise ActionFailed, "Cinc Boxes connection failed while attempting to #{description}", cause: nil
      end
    end
  end
end
