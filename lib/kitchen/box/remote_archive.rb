# Copyright 2026 Dan Webb
# SPDX-License-Identifier: Apache-2.0

require "net/http" unless defined?(Net::HTTP)
require "uri" unless defined?(URI::HTTP)
require "kitchen/errors"

module Kitchen
  module Box
    # Streams an explicitly selected archive into cache-owned temporary storage.
    class RemoteArchive
      REDIRECTS = %w{301 302 303 307 308}.freeze
      LOOPBACK = %w{localhost 127.0.0.1 ::1}.freeze

      def self.valid_url?(url)
        return false unless url.is_a?(String)

        uri = URI.parse(url)
        uri.is_a?(URI::HTTP) && !uri.host.to_s.empty? && !uri.userinfo && !uri.fragment &&
          (1..65_535).cover?(uri.port) &&
          (uri.scheme == "https" || LOOPBACK.include?(uri.hostname))
      rescue URI::InvalidURIError
        false
      end

      def initialize(url, ca_file: nil, authorization: nil)
        @url = url
        @ca_file = ca_file
        @authorization = authorization
      end

      def download(destination, bytes: nil, max_bytes: nil)
        url = @url
        6.times do
          raise UserError, "Unsupported remote box URL" unless self.class.valid_url?(url)

          uri = URI.parse(url)
          location = request(uri, destination, bytes, max_bytes)
          return unless location

          redirect = URI.join(uri.to_s, location)
          if uri.scheme == "https" && redirect.scheme != "https"
            raise UserError, "Remote box redirected from HTTPS to an insecure URL"
          end

          url = redirect.to_s
        end
        raise UserError, "Too many redirects while downloading remote box"
      rescue URI::Error, SocketError, SystemCallError, IOError, Timeout::Error, OpenSSL::SSL::SSLError,
             Net::HTTPBadResponse, Net::HTTPHeaderSyntaxError, Net::ProtocolError => e
        raise UserError, "Cannot download remote box (#{e.class})", cause: nil
      end

      private

      def certificate_store
        @certificate_store ||= OpenSSL::X509::Store.new.tap do |store|
          raise UserError, "Box download CA certificates must be in a readable file" unless File.file?(@ca_file)

          certificates = OpenSSL::X509::Certificate.load_file(@ca_file)
          store.set_default_paths
          certificates.each { |certificate| store.add_cert(certificate) }
        end
      rescue OpenSSL::X509::CertificateError, OpenSSL::X509::StoreError, SystemCallError, ArgumentError
        raise UserError, "Cannot load box download CA certificates", cause: nil
      end

      def request(uri, destination, bytes, max_bytes)
        proxy = LOOPBACK.include?(uri.hostname) ? nil : :ENV
        http = Net::HTTP.new(uri.hostname, uri.port, proxy)
        http.use_ssl = uri.scheme == "https"
        http.cert_store = certificate_store if http.use_ssl? && @ca_file
        http.open_timeout = 10
        http.read_timeout = 30
        http.max_retries = 0
        headers = { "Accept-Encoding" => "identity" }
        authorization = @authorization&.call(uri)
        headers["Authorization"] = authorization if authorization
        http.request_get(uri.request_uri, headers) do |response|
          if REDIRECTS.include?(response.code)
            return response["location"] || raise(UserError, "Remote box redirect has no location")
          end
          raise UserError, "Remote box download returned HTTP #{response.code}" unless response.code == "200"

          remaining = bytes || response.content_length
          limit = max_bytes
          if limit && remaining && remaining > limit
            raise UserError, "Remote box response exceeds the size limit"
          end

          File.open(destination, "wb", 0o600) do |archive|
            response.read_body do |chunk|
              if limit
                limit -= chunk.bytesize
                raise UserError, "Remote box response exceeds the size limit" if limit < 0
              end

              if remaining
                remaining -= chunk.bytesize
                raise UserError, "Size mismatch while downloading remote box" if remaining < 0
              end

              archive.write(chunk)
            end
          end
          raise UserError, "Size mismatch while downloading remote box" if remaining && remaining != 0
        end
        nil
      end
    end
  end
end
