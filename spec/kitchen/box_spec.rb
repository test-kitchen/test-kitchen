# Copyright 2026 Dan Webb
# SPDX-License-Identifier: Apache-2.0

require_relative "../spec_helper"
require "open3"
require "openssl"
require "socket"
require "tmpdir"
require "kitchen/box/cli"
require "kitchen/box/source"

describe Kitchen::Box::Catalog do
  before do
    @directory = Dir.mktmpdir
    @manifest = File.join(@directory, "manifest.json")
    @entry = {
      "name" => "bento/ubuntu-24.04", "version" => "202510.26.0",
      "provider" => "parallels", "architecture" => "arm64",
      "file" => "ubuntu.box", "bytes" => 3, "sha256" => Digest::SHA256.hexdigest("box")
    }
    File.write(File.join(@directory, "ubuntu.box"), "box")
  end

  after do
    FileUtils.remove_entry(@directory)
  end

  def catalog(*entries)
    File.write(@manifest, JSON.generate(entries))
    Kitchen::Box::Catalog.new(@manifest)
  end

  def resolve(source, **options)
    source.resolve(**{ name: @entry["name"], version: @entry["version"], provider: "parallels", architecture: "arm64" }.merge(options))
  end

  it "selects an exact name, version, provider and architecture" do
    alternatives = [
      @entry.merge("architecture" => "amd64", "file" => "other.box"),
      @entry.merge("provider" => "virtualbox", "file" => "other.box"),
      @entry.merge("version" => "202511.01.0", "file" => "other.box"),
    ]
    source = catalog(*alternatives, @entry)

    _(resolve(source)).must_equal File.realpath(File.join(@directory, "ubuntu.box"))
    _(source.entries(provider: "virtualbox").size).must_equal 1
    assert_raises(Kitchen::UserError) { resolve(source, version: "latest") }
  end

  it "selects the newest compatible stable version for the requested provider and architecture" do
    first = @entry.merge("version" => "1.2.9")
    latest = @entry.merge("version" => "1.2.10", "sha256" => "a" * 64)
    source = catalog(first, latest, @entry.merge("version" => "1.3.0.pre"),
      @entry.merge("version" => "1.5.0", "architecture" => "amd64"),
      @entry.merge("version" => "1.6.0", "provider" => "virtualbox"),
      @entry.merge("version" => "nightly"), @entry.merge("version" => " "))
    selection = { name: @entry["name"], provider: "parallels", architecture: "arm64" }

    _(source.find_compatible(**selection, requirement: ">= 1.2, < 2")).must_equal latest
    _(source.find_compatible(**selection, requirement: ">= 1.2, < 2", digest: first["sha256"])).must_equal first
    _(source.find_compatible(**selection, requirement: ">= 1.3.0.pre, < 2")["version"]).must_equal "1.3.0.pre"
    assert_raises(Kitchen::UserError) { source.find_compatible(**selection, requirement: "~> 2.0") }
    assert_raises(Kitchen::UserError) { source.find_compatible(**selection, requirement: ">= 1.2,") }
    assert_raises(Kitchen::UserError) { source.find_compatible(**selection, requirement: "< 1") }
    assert_raises(Kitchen::UserError) { source.find_compatible(**selection.merge(provider: nil), requirement: ">= 1") }
    assert_raises(Kitchen::UserError) { source.find_compatible(**selection.merge(architecture: nil), requirement: ">= 1") }
  end

  it "rejects duplicate identities and paths that escape the manifest directory" do
    assert_raises(Kitchen::UserError) { catalog(@entry, @entry.dup) }
    assert_raises(Kitchen::UserError) { catalog(@entry.merge("file" => "../outside.box")) }

    File.symlink(File.expand_path(__FILE__), File.join(@directory, "outside.box"))
    source = catalog(@entry.merge("file" => "outside.box"))
    assert_raises(Kitchen::UserError) { resolve(source) }
  end

  it "rejects a digest mismatch even when the archive still has the expected size" do
    source = catalog(@entry)
    File.write(File.join(@directory, "ubuntu.box"), "bad")

    _(source.verify(source.entries.first)).must_match(/ubuntu\.box\z/)
    _(assert_raises(Kitchen::UserError) { resolve(source) }.message).must_match(/SHA-256 mismatch/)
  end

  it "rejects a missing, malformed or non-array manifest" do
    _(assert_raises(Kitchen::UserError) { Kitchen::Box::Catalog.new(nil) }.message).must_match(/Specify a box manifest/)
    File.write(@manifest, "{")
    _(assert_raises(Kitchen::UserError) { Kitchen::Box::Catalog.new(@manifest) }.message).must_match(/Cannot read box manifest/)
    File.write(@manifest, "{}")
    _(assert_raises(Kitchen::UserError) { Kitchen::Box::Catalog.new(@manifest) }.message).must_match(/must contain an array/)
  end

  it "rejects missing resolution fields and a file with the wrong size" do
    source = catalog(@entry)
    _(assert_raises(Kitchen::UserError) { resolve(source, version: nil) }.message).must_match(/requires a name/)
    File.write(File.join(@directory, "ubuntu.box"), "longer")
    _(assert_raises(Kitchen::UserError) { resolve(source) }.message).must_match(/Size mismatch/)
  end

  it "lists the provider selection in table and JSON output" do
    catalog(@entry, @entry.merge("provider" => "virtualbox", "file" => "other.box"))
    cli = Kitchen::Box::CLI
    with_env("KITCHEN_BOX_MANIFEST" => @manifest) do
      output, = capture_io { cli.start(%w{list --provider parallels}) }
      _(output).must_match(/Name +Version +Provider/)
      _(output).must_include "ubuntu.box"
      _(output).wont_include "other.box"
    end
    output, = capture_io { cli.start(["list", "--json", "--manifest", @manifest, "--provider", "virtualbox"]) }
    _(JSON.parse(output).map { |row| row.fetch("file") }).must_equal ["other.box"]
  end

  it "reports and caches a compatible update without creating an instance lease" do
    File.write(File.join(@directory, "updated.box"), "new")
    latest = @entry.merge("version" => "2.1", "file" => "updated.box", "sha256" => Digest::SHA256.hexdigest("new"))
    catalog(latest, @entry.merge("version" => "3.0"), @entry.merge("version" => "2.2", "architecture" => "amd64"))
    kitchen = File.expand_path("../../bin/kitchen", __dir__)
    cache = File.join(File.dirname(@directory), "#{File.basename(@directory)}-cache")
    args = ["--manifest", @manifest, "--name", @entry["name"], "--provider", "parallels",
      "--architecture", "arm64", "--version", "2.0", "--requirement", "< 3", "--json"]

    output, error, status = Open3.capture3({ "KITCHEN_BOX_CACHE" => cache }, RbConfig.ruby, kitchen, "box", "outdated", *args, chdir: @directory)
    assert status.success?, error
    _(JSON.parse(output).values_at("current_version", "latest_version", "outdated")).must_equal ["2.0", "2.1", true]
    refute File.exist?(cache)

    output, error, status = Open3.capture3(RbConfig.ruby, kitchen, "box", "update", *args, "--cache", cache, chdir: @directory)
    assert status.success?, error
    _(JSON.parse(output).fetch("cached")).must_equal true
    plan = Kitchen::Box::Cache.new(cache).prune_plan
    _(plan.fetch(:protected)).must_be_empty
    _(plan.fetch(:removable).map { |row| row.fetch(:sha256) }).must_equal [latest.fetch("sha256")]
    _(File.read(File.join(cache, latest.fetch("sha256"), "archive.box"))).must_equal "new"

    args[args.index("2.0")] = "3.0"
    output, error, status = Open3.capture3(RbConfig.ruby, kitchen, "box", "outdated", *args[0...-1], chdir: @directory)
    assert status.success?, error
    _(output).must_include "latest match: 2.1"
  ensure
    FileUtils.rm_rf(cache) if cache
  end

  it "reports readable archives and missing archives in human-readable doctor output" do
    catalog(@entry, @entry.merge("architecture" => "amd64", "file" => "missing.box"))
    args = ["doctor", "--manifest", @manifest]
    output, = capture_io do
      _(assert_raises(SystemExit) { Kitchen::Box::CLI.start(args.dup) }.status).must_equal 1
    end
    _(output).must_match(/^OK +ubuntu\.box$/)
    _(output).must_match(/^FAIL +missing\.box .*Cannot read box/)

    output, = capture_io { Kitchen::Box::CLI.start(args + %w{--architecture arm64 --json}) }
    _(JSON.parse(output).first.fetch("checksum_verified")).must_equal false
    error = assert_raises(Kitchen::UserError) { Kitchen::Box::CLI.start(args + %w{--provider none}) }
    _(error.message).must_match(/No boxes match/)
  end

  it "lists remote entries without their query and skips downloading them in default doctor" do
    url = "https://example.invalid/archive.box"
    catalog(@entry.reject { |key| key == "file" }.merge("url" => "#{url}?token=private"))
    args = ["--manifest", @manifest, "--json"]

    output, = capture_io { Kitchen::Box::CLI.start(["list", *args]) }
    _(JSON.parse(output).first.fetch("url")).must_equal url

    output, = capture_io { Kitchen::Box::CLI.start(["doctor", *args]) }
    _(JSON.parse(output).first).must_equal(
      { "url" => url, "status" => "SKIP (use --checksum)", "checksum_verified" => false }
    )
  end

  it "continues to load local entries with a URL metadata field" do
    catalog(@entry.merge("url" => "https://example.invalid/archive.box"))
    source = Kitchen::Box::Catalog.new(@manifest)
    entry = source.entries.first

    _(entry).must_equal @entry
    _(source.verify(entry, checksum: true)).must_equal File.realpath(File.join(File.dirname(@manifest), @entry.fetch("file")))
  end

  it "rejects unsupported remote archive sources" do
    remote = @entry.reject { |key| key == "file" }
    %w{file:///tmp/archive.box http://example.invalid/archive.box https://user:secret@example.invalid/archive.box}.each do |url|
      assert_raises(Kitchen::UserError) { catalog(remote.merge("url" => url)) }
    end
  end

  it "rejects remote archive ports outside the TCP range" do
    remote = @entry.reject { |key| key == "file" }
    [0, 65_536, 999_999_999_999_999_999_999_999].each do |port|
      assert_raises(Kitchen::UserError) { catalog(remote.merge("url" => "http://127.0.0.1:#{port}/archive.box")) }
    end
  end

  it "reports failed checks as JSON and exits unsuccessfully outside a Kitchen project" do
    catalog(@entry, @entry.merge("architecture" => "amd64", "file" => "missing.box"))
    kitchen = File.expand_path("../../bin/kitchen", __dir__)
    output, stderr, status = Open3.capture3({ "KITCHEN_BOX_MANIFEST" => @manifest }, RbConfig.ruby, kitchen,
      "box", "doctor", "--checksum", "--json", chdir: @directory)

    _(status.exitstatus).must_equal 1
    _(stderr).must_be_empty
    _(JSON.parse(output).map { |row| row["checksum_verified"] }).must_equal [true, nil]
    _(JSON.parse(output).last.fetch("error")).must_match(/missing\.box/)
  end
end

describe "remote box archives" do
  before do
    @directory = Dir.mktmpdir
    source = File.join(@directory, "source")
    Dir.mkdir(source)
    @manifest = File.join(source, "manifest.json")
    @cache = Kitchen::Box::Cache.new(File.join(@directory, "cache"))
    @digest = Digest::SHA256.hexdigest("box")
  end

  after do
    FileUtils.remove_entry(@directory)
  end

  def serve(*responses, tls: nil, request_headers: nil)
    TCPServer.open("127.0.0.1", 0) do |server|
      listener = tls ? OpenSSL::SSL::SSLServer.new(server, tls) : server
      worker = Thread.new do
        responses.map do |response|
          client = listener.accept
          begin
            flunk "Expected TLS handshake rejection" if response == :rejected_tls_handshake

            request = client.gets
            headers = {}
            loop do
              header = client.gets
              break if header.nil? || header == "\r\n"

              key, _, value = header.partition(":")
              headers[key.downcase] = value.strip
            end
            request_headers << headers if request_headers
            reply = response.respond_to?(:call) ? response.call(server.addr[1]) : response
            client.write("HTTP/1.1 #{reply}")
            request.split[1]
          ensure
            client.close
          end
        rescue OpenSSL::SSL::SSLError, Errno::ECONNRESET
          raise unless response == :rejected_tls_handshake
        end
      end
      yield "#{tls ? "https" : "http"}://127.0.0.1:#{server.addr[1]}/archive.box"
      assert worker.join(5), "Expected all loopback requests to reach the server"
      worker.value
    ensure
      worker&.kill
      worker&.join
    end
  end

  def tls_fixture
    key = OpenSSL::PKey::EC.generate("prime256v1")
    certificate = OpenSSL::X509::Certificate.new
    certificate.version = 2
    certificate.serial = 1
    certificate.subject = OpenSSL::X509::Name.parse("/CN=Kitchen box test")
    certificate.issuer = certificate.subject
    certificate.public_key = key
    certificate.not_before = Time.now - 60
    certificate.not_after = Time.now + 3600
    extensions = OpenSSL::X509::ExtensionFactory.new(certificate, certificate)
    certificate.add_extension(extensions.create_extension("basicConstraints", "CA:TRUE", true))
    certificate.add_extension(extensions.create_extension("subjectAltName", "IP:127.0.0.1"))
    certificate.sign(key, OpenSSL::Digest.new("SHA256"))

    ca_file = File.join(@directory, "box-ca.pem")
    File.binwrite(ca_file, certificate.to_pem)
    context = OpenSSL::SSL::SSLContext.new
    context.cert = certificate
    context.key = key
    [context, ca_file]
  end

  def registry_metadata_response(archive_url)
    provider = { name: "utm", architecture: Kitchen::Box::Catalog.host_architecture,
                 checksum_type: "sha256", checksum: @digest, url: archive_url }
    body = JSON.generate(name: "test/ubuntu", versions: [{ version: "2.0", providers: [provider] }])
    "200 OK\r\nContent-Length: #{body.bytesize}\r\n\r\n#{body}"
  end

  def remote_catalog(url, **extra)
    File.write(@manifest, JSON.generate([{
      name: "bento/ubuntu-24.04", version: "202510.26.0", provider: "virtualbox",
      architecture: "arm64", bytes: 3, sha256: @digest, url: url, **extra
    }]))
    source = Kitchen::Box::Catalog.new(@manifest)
    [source, source.entries.first]
  end

  def doctor(status)
    args = ["doctor", "--manifest", @manifest, "--checksum", "--json"]
    output, = capture_io do
      if status == 0
        Kitchen::Box::CLI.start(args)
      else
        _(assert_raises(SystemExit) { Kitchen::Box::CLI.start(args) }.status).must_equal status
      end
    end
    JSON.parse(output).first
  end

  def url_driver(config)
    driver = Struct.new(:config, :instance) do
      include Kitchen::Box::Source
      public :box_source, :release_box_source, :validate_remote_box_source
    end
    platform = Struct.new(:name).new("ubuntu-24.04")
    driver.new({ box_cache: @cache.root }.merge(config), Struct.new(:platform).new(platform))
  end

  it "trusts a configured CA for named registry metadata and the selected archive" do
    tls, ca_file = tls_fixture
    metadata = ->(port) { registry_metadata_response("https://127.0.0.1:#{port}/payload.box") }
    payload = "200 OK\r\nContent-Length: 3\r\n\r\nbox"
    requests = serve(metadata, payload, tls: tls) do |url|
      origin = url.delete_suffix("/archive.box")
      driver = url_driver(box_registry: origin, box: { name: "test/ubuntu", version: "2.0" },
        box_download_ca_file: File.basename(ca_file), kitchen_root: @directory)
      state = {}
      archive = driver.box_source("utm", state) {}
      _(File.binread(archive)).must_equal "box"
      _(state.inspect).wont_include ca_file
      driver.release_box_source(state)
    end
    _(requests).must_equal ["/api/v1/box/test/ubuntu", "/payload.box"]
  end

  it "checks direct URLs and manifest archives with the same CA option" do
    tls, ca_file = tls_fixture
    payload = "200 OK\r\nContent-Length: 3\r\n\r\nbox"
    serve(payload, payload, tls: tls) do |url|
      driver = url_driver(box_url: url, box_sha256: @digest, box_download_ca_file: ca_file)
      state = {}
      _(File.binread(driver.box_source("utm", state) {})).must_equal "box"
      driver.release_box_source(state)

      remote_catalog(url)
      der_file = File.join(@directory, "box-ca.der")
      File.binwrite(der_file, tls.cert.to_der)
      output, = capture_io do
        Kitchen::Box::CLI.start(["doctor", "--manifest", @manifest, "--checksum", "--json", "--ca-file", der_file])
      end
      _(JSON.parse(output).first.fetch("checksum_verified")).must_equal true
    end
  end

  it "authorises registry HTTPS requests but withholds the token on a cross-origin archive redirect" do
    tls, ca_file = tls_fixture
    registry_headers = []
    mirror_headers = []
    env = "KITCHEN_TEST_BOX_REGISTRY_BEARER"
    token = "fixture-token.Value-_="
    payload = "200 OK\r\nContent-Length: 3\r\n\r\nbox"

    serve(payload, tls: tls, request_headers: mirror_headers) do |mirror_url|
      metadata = ->(port) { registry_metadata_response("https://127.0.0.1:#{port}/private.box") }
      same_origin_redirect = "302 Found\r\nLocation: /resolved.box\r\nContent-Length: 0\r\n\r\n"
      redirect = "302 Found\r\nLocation: #{mirror_url}\r\nContent-Length: 0\r\n\r\n"
      serve(metadata, same_origin_redirect, redirect, tls: tls, request_headers: registry_headers) do |url|
        driver = url_driver(box_registry: url.delete_suffix("/archive.box"), box: { name: "test/ubuntu", version: "2.0" },
          box_download_ca_file: ca_file, box_registry_token_env: env)
        state = {}
        with_env(env => token) do
          archive = driver.box_source("utm", state) {}
          _(File.binread(archive)).must_equal "box"
        end
        with_env(env => nil) { _(File.binread(driver.box_source("utm", state) {})).must_equal "box" }
        _(state.inspect).wont_include token
        driver.release_box_source(state)
      end
    end

    _(registry_headers.map { |headers| headers.fetch("authorization") }).must_equal ["Bearer #{token}"] * 3
    refute mirror_headers.first.key?("authorization")
  end

  it "reports invalid registry tokens without connecting or exposing their values" do
    env = "KITCHEN_TEST_BOX_REGISTRY_BEARER"
    registry = Kitchen::Box::Registry.new("https://127.0.0.1:1", token_env: env)
    [nil, "", "secret\r\nextra", "secret=extra"].each do |token|
      with_env(env => token) do
        error = assert_raises(Kitchen::UserError) { registry.catalog("test/ubuntu") }
        _(error.message).must_include "must hold a valid bearer token"
        _(error.message).wont_include "secret"
      end
    end

    registry = Kitchen::Box::Registry.new("http://127.0.0.1:1", token_env: env)
    with_env(env => "fixture-token") do
      error = assert_raises(Kitchen::UserError) { registry.catalog("test/ubuntu") }
      _(error.message).must_include "requires HTTPS"
    end
  end

  it "rejects invalid byte sequences as Kitchen credential errors" do
    invalid = "secret\xff".b.force_encoding("UTF-8")
    origin = "https://127.0.0.1:1"
    error = assert_raises(Kitchen::UserError) { Kitchen::Box::Registry.new(origin, token_env: invalid) }
    _(error.message).must_equal "Registry token setting must name an environment variable"

    env = "KITCHEN_TEST_BOX_REGISTRY_BEARER"
    registry = Kitchen::Box::Registry.new(origin, token_env: env)
    ENV.stubs(:[]).with(env).returns(invalid)
    error = assert_raises(Kitchen::UserError) { registry.catalog("test/ubuntu") }
    _(error.message).must_include "must hold a valid bearer token"
    _(error.message).wont_include "secret"
  end

  it "requires valid certificate trust and keeps checking hostnames with custom CAs" do
    tls, ca_file = tls_fixture
    serve(:rejected_tls_handshake, :rejected_tls_handshake, tls: tls) do |url|
      destination = File.join(@directory, "no-archive.box")
      error = assert_raises(Kitchen::UserError) { Kitchen::Box::RemoteArchive.new(url).download(destination) }
      _(error.message).must_include "SSLError"

      wrong_host = url.sub("127.0.0.1", "localhost")
      error = assert_raises(Kitchen::UserError) do
        Kitchen::Box::RemoteArchive.new(wrong_host, ca_file: ca_file).download(destination)
      end
      _(error.message).must_include "SSLError"
      refute File.exist?(destination)
    end
  end

  it "rejects an invalid configured bundle before connecting" do
    ca_file = File.join(@directory, "broken.pem")
    File.write(ca_file, "invalid")
    error = assert_raises(Kitchen::UserError) do
      Kitchen::Box::RemoteArchive.new("https://127.0.0.1:1/archive.box", ca_file: ca_file).download(@manifest)
    end
    _(error.message).must_equal "Cannot load box download CA certificates"
    _(error.cause).must_be_nil
    refute File.exist?(@manifest)
  end

  it "reports invalid CA configuration paths as a Kitchen error" do
    driver = url_driver(box_url: "https://example.invalid/archive.box", box_download_ca_file: "bad\0path")
    error = assert_raises(Kitchen::ActionFailed) { driver.validate_remote_box_source("utm") }
    _(error.message).must_equal "Invalid file path in driver.box_download_ca_file"
  end

  it "rejects a PEM file containing only a certificate revocation list" do
    tls, ca_file = tls_fixture
    crl = OpenSSL::X509::CRL.new
    crl.issuer = tls.cert.subject
    crl.last_update = Time.now - 60
    crl.next_update = Time.now + 3600
    crl.sign(tls.key, OpenSSL::Digest.new("SHA256"))
    File.binwrite(ca_file, crl.to_pem)

    error = assert_raises(Kitchen::UserError) do
      Kitchen::Box::RemoteArchive.new("https://127.0.0.1:1/archive.box", ca_file: ca_file).download(@manifest)
    end
    _(error.message).must_equal "Cannot load box download CA certificates"
    refute File.exist?(@manifest)
  end

  it "expands a template and reuses the archive during an unpinned retry" do
    state = {}
    driver = nil
    archive = nil
    requests = serve("200 OK\r\nContent-Length: 3\r\n\r\nbox") do |url|
      driver = url_driver(
        box_server: url.delete_suffix("/archive.box") + "/",
        box_namespace: "bento",
        box_url_template: "%{server}/%{namespace}/%{platform}/%{version}/%{provider}/%{arch}.box",
        box_version: "202510.26.0"
      )
      assert driver.validate_remote_box_source("virtualbox")
      refute File.exist?(@cache.root)
      archive = driver.box_source("virtualbox", state) do
        _(state.fetch(:box_cache_lease).fetch(:digest)).must_equal @digest
        refute File.exist?(@cache.root)
      end
    end
    arch = Kitchen::Box::Catalog.host_architecture
    _(requests).must_equal ["/bento/ubuntu-24.04/202510.26.0/virtualbox/#{arch}.box"]
    _(File.binread(archive)).must_equal "box"
    _(driver.box_source("virtualbox", state) { flunk "Unexpected checkpoint" }).must_equal archive
    driver.config[:box_version] = "next"
    _(assert_raises(Kitchen::ActionFailed) { driver.box_source("virtualbox", state) }.message).must_match(/Run kitchen destroy/)
    driver.release_box_source(state)
    _(state).must_be_empty
  end

  it "uses an explicit URL over the template and verifies the optional checksum" do
    requests = serve("200 OK\r\nContent-Length: 3\r\n\r\nbad") do |url|
      driver = url_driver(box_url: url, box_url_template: "%{unused}", box_sha256: @digest)

      error = assert_raises(Kitchen::ActionFailed) { driver.box_source("parallels", {}) {} }
      _(error.message).must_match(/SHA-256/)
      _(Dir.glob(File.join(@cache.root, "*", "archive.box"))).must_be_empty
    end
    _(requests).must_equal ["/archive.box"]
  end

  it "rejects invalid URL configuration during preflight" do
    driver = url_driver(box_url_template: "https://example.org/%{version}/archive.box")
    error = assert_raises(Kitchen::ActionFailed) { driver.validate_remote_box_source("utm") }
    _(error.message).must_match(/Missing value.*version/)

    driver.config[:box] = "local.box"
    refute driver.validate_remote_box_source("utm")

    driver.config[:box_url] = "https://example.org/archive.box"
    error = assert_raises(Kitchen::ActionFailed) { driver.validate_remote_box_source("utm") }
    _(error.message).must_match(/either driver.box or driver.box_url/)
  end

  it "rejects an invalid cache root before an unpinned URL download" do
    File.write(@cache.root, "not a directory")
    driver = url_driver(box_url: "http://127.0.0.1:1/archive.box")

    error = assert_raises(Kitchen::ActionFailed) { driver.validate_remote_box_source("utm") }
    _(error.message).must_match(/Invalid box cache directory/)
    error = assert_raises(Kitchen::ActionFailed) { driver.box_source("utm", {}) { flunk "Unexpected checkpoint" } }
    _(error.message).must_match(/Invalid box cache directory/)
  end

  it "rejects a cache root beneath a regular file before an unpinned URL download" do
    ancestor = File.join(@directory, "not-a-directory")
    File.write(ancestor, "not a directory")
    driver = url_driver(box_url: "http://127.0.0.1:1/archive.box", box_cache: File.join(ancestor, "cache", "boxes"))

    error = assert_raises(Kitchen::ActionFailed) { driver.validate_remote_box_source("utm") }
    _(error.message).must_match(/Invalid box cache directory/)
    error = assert_raises(Kitchen::ActionFailed) { driver.box_source("utm", {}) { flunk "Unexpected checkpoint" } }
    _(error.message).must_match(/Invalid box cache directory/)
  end

  it "verifies a redirected archive in doctor and leaves the cache untouched" do
    requests = serve("302 Found\r\nLocation: /download.box\r\nContent-Length: 0\r\n\r\n",
      "200 OK\r\nContent-Length: 3\r\n\r\nbox") do |url|
      remote_catalog("#{url}?token=private")
      _(doctor(0)).must_equal({ "url" => url, "checksum_verified" => true })
      refute File.exist?(@cache.root)
    end
    _(requests).must_equal ["/archive.box?token=private", "/download.box"]
  end

  it "acquires a pinned archive and reuses it after the endpoint stops serving" do
    source = entry = path = nil
    serve("200 OK\r\nContent-Length: 3\r\n\r\nbox") do |url|
      source, entry = remote_catalog(url)
      path = @cache.fetch(source, entry, SecureRandom.uuid)
      _(File.binread(path)).must_equal "box"
    end
    _(@cache.fetch(source, entry, SecureRandom.uuid)).must_equal path
  end

  it "uses the primary without asking its mirror when the primary verifies" do
    requests = serve("200 OK\r\nContent-Length: 3\r\n\r\nbox") do |url|
      source, entry = remote_catalog(url, mirrors: ["#{url}?mirror=secret"])
      _(File.binread(@cache.prefetch(source, entry))).must_equal "box"
    end
    _(requests).must_equal ["/archive.box"]
  end

  it "tries mirrors in order and verifies the same archive pins for each" do
    requests = serve("503 Unavailable\r\nContent-Length: 0\r\n\r\n",
      "200 OK\r\nContent-Length: 3\r\n\r\nbad", "200 OK\r\nContent-Length: 3\r\n\r\nbox") do |url|
      source, entry = remote_catalog(url, mirrors: ["#{url}?mirror=1", "#{url}?mirror=2"])
      _(File.binread(@cache.prefetch(source, entry))).must_equal "box"
    end
    _(requests).must_equal ["/archive.box", "/archive.box?mirror=1", "/archive.box?mirror=2"]
  end

  it "redacts mirror credentials and leaves no published archive when every source fails" do
    serve("503 Unavailable\r\nContent-Length: 0\r\n\r\n", "200 OK\r\nContent-Length: 3\r\n\r\nbad") do |url|
      source, entry = remote_catalog("#{url}?token=private", mirrors: ["#{url}?token=mirror-secret"])
      output, = capture_io { Kitchen::Box::CLI.start(["list", "--manifest", @manifest, "--json"]) }
      _(JSON.parse(output).first.fetch("mirrors")).must_equal [url]
      error = assert_raises(Kitchen::UserError) { @cache.prefetch(source, entry) }
      _(error.message).must_include "source 1: Remote box download returned HTTP 503"
      _(error.message).must_include "source 2: SHA-256"
      _(error.message).wont_match(/private|mirror-secret/)
      refute File.exist?(File.join(@cache.root, @digest, "archive.box"))
    end
  end

  it "reports the redacted mirror that verified in doctor" do
    serve("503 Unavailable\r\nContent-Length: 0\r\n\r\n", "200 OK\r\nContent-Length: 3\r\n\r\nbox") do |url|
      mirror = url.sub("archive.box", "mirror.box")
      remote_catalog(url, mirrors: ["#{mirror}?token=private"])
      output, = capture_io do
        Kitchen::Box::CLI.start(["doctor", "--manifest", @manifest, "--checksum"])
      end
      _(output.strip).must_equal "OK  #{mirror}"
    end
  end

  it "does not include source text from malformed JSON in the exception" do
    File.write(@manifest, '[{"mirrors":[x,"https://example.invalid/?token=secret"]}]')
    error = assert_raises(Kitchen::UserError) { Kitchen::Box::Catalog.new(@manifest) }
    _(error.message).must_include "invalid JSON"
    _(error.message).wont_include "secret"
    _(error.cause).must_be_nil
  end

  it "rejects malformed and insecure mirror settings before acquisition" do
    primary = "https://example.invalid/archive.box"
    [[], primary, ["http://example.invalid/archive.box"], [{ url: primary }]].each do |mirrors|
      assert_raises(Kitchen::UserError) { remote_catalog(primary, mirrors: mirrors) }
    end
  end

  it "loads a named registry box from the first verified archive source" do
    protocol = lambda do |port|
      architecture = Kitchen::Box::Catalog.host_architecture
      provider = { name: "utm", architecture: architecture, checksum_type: "sha256", checksum: @digest }
      versions = [
        { version: "1.0", providers: [provider.merge(checksum_type: "md5", url: "http://127.0.0.1:#{port}/old.box")] },
        { version: "1.1", providers: [provider.merge(url: "http://127.0.0.1:#{port}/new.box")] },
        { version: "1.2", status: "revoked", providers: [provider] },
        { version: "1.3", providers: [provider.merge(name: "parallels")] },
        { version: "1.4", providers: [provider.merge(architecture: "i386")] },
      ]
      body = JSON.generate(name: "fixture/ubuntu", versions: versions)
      "200 OK\r\nContent-Length: #{body.bytesize}\r\n\r\n#{body}"
    end
    requests = serve(protocol, "404 Not Found\r\nContent-Length: 0\r\n\r\n",
      "200 OK\r\nContent-Length: 3\r\n\r\nbad", "200 OK\r\nContent-Length: 3\r\n\r\nbox") do |url|
      driver_class = Struct.new(:config) do
        include Kitchen::Box::Source
        public :box_source, :release_box_source
      end
      box = {
        name: "fixture/ubuntu", version_requirement: ">= 1, < 2", mirrors: ["#{url}?mirror=first", "#{url}?mirror=second"]
      }
      driver = driver_class.new({ box: box,
        box_registry: url.delete_suffix("/archive.box"), box_cache: @cache.root })
      state = {}
      path = driver.box_source("utm", state) {}
      _(File.read(path)).must_equal "box"
      _(state.fetch(:box_cache_lease).fetch(:digest)).must_equal @digest
      _(JSON.generate(state)).wont_match(%r{/new.box|mirror=})
      driver.release_box_source(state)
      _(state).must_be_empty
    end
    _(requests).must_equal ["/api/v1/box/fixture/ubuntu", "/new.box", "/archive.box?mirror=first", "/archive.box?mirror=second"]
  end

  it "retries a leased registry archive offline and rejects source changes and corrupt bytes" do
    metadata = lambda do |port|
      artifact = { name: "utm", architecture: Kitchen::Box::Catalog.host_architecture, checksum_type: "sha256",
                   checksum: @digest, url: "http://127.0.0.1:#{port}/box.tar?archive=secret" }
      body = JSON.generate(name: "fixture/ubuntu", versions: [{ version: "1", providers: [artifact] }])
      "200 OK\r\nContent-Length: #{body.bytesize}\r\n\r\n#{body}"
    end
    driver_class = Struct.new(:config) do
      include Kitchen::Box::Source
      public :box_source, :release_box_source
    end
    state = {}
    driver = path = nil
    serve(metadata, "200 OK\r\nContent-Length: 3\r\n\r\nbox", metadata) do |url|
      driver = driver_class.new({
        box: { name: "fixture/ubuntu", version_requirement: ">= 1", metadata_url: "#{url}?metadata=secret" },
        box_cache: @cache.root,
      })
      path = driver.box_source("utm", state) {}
      _(state.dig(:box_cache_lease, :url_fingerprint)).must_match(/\A[a-f0-9]{64}\z/)
      _(JSON.generate(state)).wont_include "secret"
      original = state.fetch(:box_cache_lease).delete(:url_fingerprint)
      checkpoints = 0
      _(driver.box_source("utm", state) { checkpoints += 1 }).must_equal path
      _(state.dig(:box_cache_lease, :url_fingerprint)).must_equal original
      _(checkpoints).must_equal 1
    end

    _(driver.box_source("utm", state) { flunk "Unexpected checkpoint" }).must_equal path
    driver.config[:box][:version_requirement] = ">= 2"
    error = assert_raises(Kitchen::ActionFailed) { driver.box_source("utm", state) {} }
    _(error.message).must_include "Run kitchen destroy"
    driver.config[:box][:version_requirement] = ">= 1"
    File.write(path, "bad")
    error = assert_raises(Kitchen::ActionFailed) { driver.box_source("utm", state) {} }
    _(error.message).must_include "Cannot download remote box"
    driver.release_box_source(state)
    _(state).must_be_empty
  end

  it "verifies an explicit metadata URL and rejects mismatched bytes before publishing" do
    metadata = lambda do |port|
      provider = { name: "utm", architecture: Kitchen::Box::Catalog.host_architecture, checksum_type: "sha256",
                   checksum: @digest, url: "http://127.0.0.1:#{port}/payload.box" }
      body = JSON.generate(name: "fixture/ubuntu", versions: [{ version: "1", providers: [provider] }])
      "200 OK\r\nContent-Length: #{body.bytesize}\r\n\r\n#{body}"
    end
    requests = serve(metadata, "200 OK\r\nContent-Length: 3\r\n\r\nbad", "200 OK\r\nContent-Length: 3\r\n\r\nbox") do |url|
      source = Kitchen::Box::Registry.new(nil, metadata_url: url).catalog("fixture/ubuntu")
      entry = source.find(name: "fixture/ubuntu", version: "1", provider: "utm")
      _(assert_raises(Kitchen::UserError) { @cache.prefetch(source, entry) }.message).must_include "SHA-256"
      refute File.exist?(File.join(@cache.root, @digest, "archive.box"))
      _(File.read(@cache.prefetch(source, entry))).must_equal "box"
    end
    _(requests).must_equal ["/archive.box", "/payload.box", "/payload.box"]
  end

  it "checks registry versions and prefetches from explicit metadata without acquiring a lease" do
    metadata = lambda do |port|
      artifact = { name: "utm", architecture: Kitchen::Box::Catalog.host_architecture, checksum_type: "sha256",
                   checksum: @digest, url: "http://127.0.0.1:#{port}/new.box" }
      body = JSON.generate(name: "fixture/ubuntu", versions: [{ version: "2", providers: [artifact] }])
      "200 OK\r\nContent-Length: #{body.bytesize}\r\n\r\n#{body}"
    end
    requests = serve(metadata, metadata, "404 Not Found\r\nContent-Length: 0\r\n\r\n",
      "200 OK\r\nContent-Length: 3\r\n\r\nbox") do |url|
      registry = url.delete_suffix("/archive.box")
      args = %w{--name fixture/ubuntu --provider utm --version 1 --json}

      output, = capture_io { Kitchen::Box::CLI.start(["outdated", "--registry", registry, *args]) }
      _(JSON.parse(output).values_at("outdated", "latest_version")).must_equal [true, "2"]
      refute File.exist?(@cache.root)

      output, = capture_io do
        Kitchen::Box::CLI.start(["update", "--metadata-url", url, "--archive-mirrors", "#{url}?mirror=archive",
          "--cache", @cache.root, *args])
      end
      _(JSON.parse(output).fetch("cached")).must_equal true
      _(@cache.prune_plan.fetch(:removable).first.fetch(:sha256)).must_equal @digest
      _(@cache.prune_plan.fetch(:protected)).must_be_empty
    end
    _(requests).must_equal ["/api/v1/box/fixture/ubuntu", "/archive.box", "/new.box", "/archive.box?mirror=archive"]
  end

  it "rejects invalid registry mirror settings without loading metadata" do
    origin = "https://example.invalid"
    [false, [], origin, ["http://example.invalid/archive.box"]].each do |mirrors|
      error = assert_raises(Kitchen::UserError) { Kitchen::Box::Registry.new(origin, mirrors: mirrors) }
      _(error.message).must_include "nonempty list of supported URLs"
    end
  end

  it "fails closed when explicit metadata advertises an unsupported checksum" do
    body = JSON.generate(name: "fixture/ubuntu", versions: [{ version: "1",
                                                              providers: [{ name: "utm", architecture: Kitchen::Box::Catalog.host_architecture, checksum_type: "md5" }] }])
    requests = serve("200 OK\r\nContent-Length: #{body.bytesize}\r\n\r\n#{body}") do |url|
      source = Kitchen::Box::Registry.new(nil, metadata_url: url)
      _(assert_raises(Kitchen::UserError) { source.catalog("fixture/ubuntu").find(name: "fixture/ubuntu", version: "1", provider: "utm") }.message).must_include "SHA-256"
    end
    _(requests).must_equal ["/archive.box"]
  end

  it "reports rejected HTTPS proxy connections as JSON download failures" do
    url = "https://example.invalid/archive.box"
    remote_catalog("#{url}?token=private")

    requests = serve("407 Proxy Authentication Required\r\nContent-Length: 0\r\n\r\n") do |proxy_url|
      with_env("http_proxy" => proxy_url.delete_suffix("/archive.box"), "no_proxy" => nil, "NO_PROXY" => nil) do
        _(doctor(1)).must_equal({ "url" => url, "error" => "Cannot download remote box (Net::HTTPClientException)" })
      end
    end
    _(requests).must_equal ["example.invalid:443"]
  end

  {
    "corrupt archive" => ["200 OK\r\nContent-Length: 3\r\n\r\nbad", /SHA-256 or size mismatch/],
    "truncated archive" => ["200 OK\r\nContent-Length: 3\r\n\r\nbo", /Size mismatch|Cannot download remote box \(EOFError\)/],
    "oversized archive" => ["200 OK\r\nContent-Length: 4\r\n\r\nbox!", /Size mismatch/],
    "HTTP error" => ["404 Not Found\r\nContent-Length: 0\r\n\r\n", /HTTP 404/],
    "unsupported redirect" => ["302 Found\r\nLocation: file:///archive.box\r\nContent-Length: 0\r\n\r\n", /Unsupported remote box URL/],
    "redirect to an invalid port" => ["302 Found\r\nLocation: http://127.0.0.1:999999999999999999999999/archive.box\r\nContent-Length: 0\r\n\r\n", /Unsupported remote box URL/],
  }.each do |description, (response, message)|
    it "rejects a remote #{description} in doctor and cache" do
      serve(response, response) do |url|
        source, entry = remote_catalog("#{url}?token=private")
        result = doctor(1)
        _(result.fetch("url")).must_equal url
        _(result.fetch("error")).must_match message
        error = assert_raises(Kitchen::UserError) { @cache.fetch(source, entry, SecureRandom.uuid) }
        _(error.message).must_match message
      end
      _(Dir.children(File.join(@cache.root, @digest)).sort).must_equal %w{leases lock}
    end
  end
end

describe Kitchen::Box::Cache do
  before do
    @directory = Dir.mktmpdir
    @source = File.join(@directory, "nas")
    FileUtils.mkdir_p(@source)
    @archive = File.join(@source, "ubuntu.box")
    @manifest = File.join(@source, "manifest.json")
    @entry = {
      "name" => "bento/ubuntu-24.04", "version" => "202510.26.0",
      "provider" => "virtualbox", "architecture" => "arm64",
      "file" => "ubuntu.box", "bytes" => 3, "sha256" => Digest::SHA256.hexdigest("box")
    }
    File.write(@archive, "box")
    File.write(@manifest, JSON.generate([@entry]))
    @catalog = Kitchen::Box::Catalog.new(@manifest)
    @cache = Kitchen::Box::Cache.new(File.join(@directory, "cache"))
  end

  after do
    FileUtils.remove_entry(@directory)
  end

  it "reuses the local copy and protects it until all instance leases are released" do
    token = SecureRandom.uuid
    other = SecureRandom.uuid
    path = @cache.fetch(@catalog, @entry, token)
    _(File.read(path)).must_equal "box"
    refute File.identical?(path, @archive)
    File.rename(@archive, File.join(@source, "offline.box"))
    _(@cache.fetch(@catalog, @entry, other)).must_equal path

    @cache.release(@entry.fetch("sha256"), token)
    plan = @cache.prune_plan
    _(plan.fetch(:protected).first.fetch(:path)).must_equal path
    _(plan.fetch(:reclaimable_bytes)).must_equal 0

    @cache.release(@entry.fetch("sha256"), other)
    plan = @cache.prune_plan
    _(plan.fetch(:removable).first.fetch(:path)).must_equal path
    _(plan.fetch(:reclaimable_bytes)).must_equal 3
    _(File.read(path)).must_equal "box"
    _(File.read(File.join(@source, "offline.box"))).must_equal "box"
  end

  it "keeps an entry with a cache operation in progress" do
    token = SecureRandom.uuid
    path = @cache.fetch(@catalog, @entry, token)
    @cache.release(@entry.fetch("sha256"), token)
    File.open(File.join(File.dirname(path), "lock"), "r+") do |lock|
      assert lock.flock(File::LOCK_EX)
      _(@cache.prune_plan.fetch(:protected).first.fetch(:reason)).must_equal "cache operation in progress"
    end
  end

  it "previews reclaimable bytes separately from leased archives and filters by provider" do
    token = SecureRandom.uuid
    @cache.fetch(@catalog, @entry, token)
    second = @entry.merge("provider" => "parallels", "file" => "second.box", "sha256" => Digest::SHA256.hexdigest("two"))
    File.write(File.join(@source, "second.box"), "two")
    @cache.fetch(@catalog, second, token)
    @cache.release(second.fetch("sha256"), token)
    args = ["prune", "--cache", @cache.root, "--dry-run"]

    output, = capture_io { Kitchen::Box::CLI.start(args.dup) }
    _(output).must_match(%r{^Keep +.*virtualbox/arm64.*in use})
    _(output).must_match(%r{^Would remove +.*parallels/arm64.*3 bytes})
    _(output).must_match(/1 archive\(s\), 3 bytes reclaimable/)

    output, = capture_io { Kitchen::Box::CLI.start(args + %w{--provider virtualbox --json}) }
    plan = JSON.parse(output)
    _(plan.fetch("removable")).must_be_empty
    _(plan.fetch("reclaimable_bytes")).must_equal 0
    _(plan.fetch("protected").first.fetch("provider")).must_equal "virtualbox"
    assert_raises(Kitchen::UserError) { Kitchen::Box::CLI.start(["prune", "--cache", @cache.root]) }
  end

  it "protects an archive with a hard link or a missing lease directory" do
    token = SecureRandom.uuid
    path = @cache.fetch(@catalog, @entry, token)
    @cache.release(@entry.fetch("sha256"), token)
    link = File.join(@directory, "still-in-use.box")
    File.link(path, link)
    _(@cache.prune_plan.fetch(:protected).first.fetch(:reason)).must_equal "archive has another hard link"

    File.unlink(link)
    Dir.rmdir(File.join(File.dirname(path), "leases"))
    _(@cache.prune_plan.fetch(:protected).first.fetch(:reason)).must_equal "lease directory unavailable"
    @cache.release(@entry.fetch("sha256"), token)
    assert File.file?(path)
  end

  it "ignores incomplete entries and rejects invalid lease references" do
    _(@cache.prune_plan.fetch(:removable)).must_be_empty
    @cache.release(@entry.fetch("sha256"), SecureRandom.uuid)
    assert_raises(Kitchen::UserError) { @cache.release(@entry.fetch("sha256"), "../bad") }
    assert_raises(Kitchen::UserError) { @cache.release("bad", SecureRandom.uuid) }

    path = @cache.fetch(@catalog, @entry, SecureRandom.uuid)
    FileUtils.mkdir_p(File.join(@cache.root, "unknown"))
    FileUtils.mkdir_p(File.join(@cache.root, "0" * 64))
    File.write(File.join(File.dirname(path), "metadata.json"), "null")
    _(@cache.prune_plan.fetch(:protected)).must_be_empty
    File.write(File.join(File.dirname(path), "metadata.json"), "{")
    _(@cache.prune_plan.fetch(:removable)).must_be_empty
  end

  it "does not publish a downloaded archive until its identity is recorded" do
    digest = @entry.fetch("sha256")
    @cache.define_singleton_method(:remember_identity) { |*| raise IOError, "fixture interruption" }
    assert_raises(Kitchen::UserError) { @cache.fetch(@catalog, @entry, SecureRandom.uuid) }
    refute File.exist?(File.join(@cache.root, digest, "archive.box"))
  end

  it "does not publish a new lease for an existing archive before recording its identity" do
    @cache.prefetch(@catalog, @entry)
    digest = @entry.fetch("sha256")
    token = SecureRandom.uuid
    second_entry = @entry.merge("name" => "renamed/ubuntu-24.04")
    @cache.define_singleton_method(:remember_identity) { |*| raise IOError, "fixture interruption" }

    assert_raises(Kitchen::UserError) { @cache.fetch(@catalog, second_entry, token) }
    _(@cache.verified_leased_archive(digest, token)).must_be_nil
  end

  it "restores a damaged cache copy from the verified source" do
    token = SecureRandom.uuid
    path = @cache.fetch(@catalog, @entry, token)
    File.write(path, "broken")
    _(@cache.fetch(@catalog, @entry, token)).must_equal path
    _(File.read(path)).must_equal "box"
  end

  it "protects and filters each manifest identity for a shared archive and counts its bytes once" do
    token = SecureRandom.uuid
    path = @cache.fetch(@catalog, @entry, token)
    File.write(File.join(File.dirname(path), "metadata.json"), JSON.generate(@entry))
    other = @entry.merge("name" => "renamed/ubuntu-24.04", "provider" => "parallels")
    _(@cache.fetch(@catalog, other, token)).must_equal path

    plan = @cache.prune_plan(name: other.fetch("name"), provider: "parallels")
    _(plan.fetch(:protected).first.fetch(:path)).must_equal path
    _(@cache.prune_plan(name: other.fetch("name"), provider: "virtualbox").fetch(:protected)).must_be_empty
    @cache.release(@entry.fetch("sha256"), token)
    _(@cache.prune_plan.fetch(:reclaimable_bytes)).must_equal 3
    _(@cache.prune_plan(provider: "virtualbox").fetch(:reclaimable_bytes)).must_equal 0
    _(@cache.prune_plan(provider: "parallels").fetch(:reclaimable_bytes)).must_equal 0
    _(@cache.prune(provider: "parallels").fetch(:removed)).must_be_empty
    assert File.file?(path)
  end

  it "removes only the requested unleased archive and preserves the lock for reuse" do
    token = SecureRandom.uuid
    path = @cache.fetch(@catalog, @entry, token)
    digest = @entry.fetch("sha256")
    other_file = File.join(@catalog.directory, "other.box")
    File.write(other_file, "alt")
    other = @entry.merge("file" => "other.box", "sha256" => Digest::SHA256.hexdigest("alt"))
    untouched = @cache.prefetch(@catalog, other)
    lock = File.join(File.dirname(path), "lock")
    inode = File.stat(lock).ino

    _(@cache.prune(sha256: digest).fetch(:removed)).must_be_empty
    @cache.release(digest, token)

    kitchen = File.expand_path("../../bin/kitchen", __dir__)
    output, error, status = Open3.capture3(RbConfig.ruby, kitchen, "box", "remove", digest,
      "--cache", @cache.root, "--json", chdir: @directory)
    assert status.success?, error
    _(JSON.parse(output).fetch("reclaimed_bytes")).must_equal 3
    refute File.exist?(path)
    assert File.file?(untouched)
    _(File.stat(lock).ino).must_equal inode
    _(File.read(@cache.fetch(@catalog, @entry, token))).must_equal "box"
  end

  it "lists every matching cached identity and republishes an independent checked copy offline" do
    path = @cache.prefetch(@catalog, @entry)
    other = @entry.merge("provider" => "utm")
    @cache.prefetch(@catalog, other)
    digest = @entry.fetch("sha256")
    kitchen = File.expand_path("../../bin/kitchen", __dir__)
    env = { "KITCHEN_BOX_MANIFEST" => nil }
    run = ->(*args) { Open3.capture3(env, RbConfig.ruby, kitchen, "box", *args, "--cache", @cache.root, "--json", chdir: @directory) }

    output, error, status = run.call("cached")
    assert status.success?, error
    _(JSON.parse(output).map { |row| row.fetch("provider") }.sort).must_equal ["utm", @entry.fetch("provider")].sort

    output, error, status = run.call("cached", "--provider", "utm")
    assert status.success?, error
    _(JSON.parse(output).map { |row| row.fetch("provider") }).must_equal ["utm"]

    archive = File.join(@directory, "repackaged.box")
    output, error, status = run.call("repackage", digest, archive)
    assert status.success?, error
    _(JSON.parse(output).fetch("path")).must_equal File.realpath(archive)
    _(Digest::SHA256.file(archive).hexdigest).must_equal digest
    _(File.stat(archive).mode & 0o777).must_equal 0o600 unless Gem.win_platform?
    refute File.identical?(archive, path)
    _, error, status = run.call("repackage", digest, archive)
    refute status.success?
    _(error).must_include "already exists"
    _(Digest::SHA256.file(archive).hexdigest).must_equal digest

    File.write(path, "bad")
    corrupt = File.join(@directory, "corrupt.box")
    _, error, status = run.call("repackage", digest, corrupt)
    refute status.success?
    _(error).must_include "SHA-256 mismatch"
    refute File.exist?(corrupt)
    refute File.exist?(File.join(@cache.root, "inside.box"))
    assert_raises(Kitchen::UserError) { @cache.repackage(digest, File.join(@cache.root, "inside.box")) }
  end

  it "preserves a cached archive when it is also beside the configured source manifest" do
    path = @cache.prefetch(@catalog, @entry)
    manifest = File.join(File.dirname(path), "source.json")
    File.write(manifest, JSON.generate([@entry.merge("file" => "archive.box")]))
    kitchen = File.expand_path("../../bin/kitchen", __dir__)
    nested = File.join(File.dirname(path), "nested")
    Dir.mkdir(nested)
    link = File.join(@directory, "fixture-link")
    File.symlink(nested, link)
    env = { "KITCHEN_BOX_MANIFEST" => "#{link}/../source.json" }
    %w{--apply --dry-run}.each do |mode|
      _, error, status = Open3.capture3(env, RbConfig.ruby, kitchen, "box", "prune", mode,
        "--cache", @cache.root, chdir: @directory)
      refute status.success?
      _(error).must_include "outside the manifest directory"
    end
    _(File.read(path)).must_equal "box"
    assert File.file?(manifest)
  end

  it "rechecks a lease acquired after the prune preview under the entry lock" do
    path = @cache.prefetch(@catalog, @entry)
    catalog, entry, token = @catalog, @entry, SecureRandom.uuid
    @cache.define_singleton_method(:prune_plan) do |**filters|
      super(**filters).tap { fetch(catalog, entry, token) }
    end

    result = @cache.prune
    _(result.fetch(:removed)).must_be_empty
    _(result.fetch(:protected).first.fetch(:reason)).must_equal "in use by a Kitchen instance"
    assert File.file?(path)
  end

  it "rejects a cache destination containing the source manifest directory" do
    destination = File.join(@cache.root, @entry.fetch("sha256"))
    [destination, File.join(destination, "nas")].each do |source|
      FileUtils.mkdir_p(source)
      manifest = File.join(source, "metadata.json")
      records = JSON.generate([@entry])
      File.write(manifest, records)
      File.write(File.join(source, "ubuntu.box"), "box")
      catalog = Kitchen::Box::Catalog.new(manifest)

      error = assert_raises(Kitchen::UserError) { @cache.fetch(catalog, @entry, SecureRandom.uuid) }
      _(error.message).must_match(/outside the manifest directory/)
      _(File.read(manifest)).must_equal records
      refute File.exist?(File.join(destination, "lock"))
    end
  end

  it "rejects a lease symlink and a replaced cache-root symlink" do
    token = SecureRandom.uuid
    digest = @entry.fetch("sha256")
    path = @cache.fetch(@catalog, @entry, token)
    lease = File.join(File.dirname(path), "leases", token)
    outside = File.join(@directory, "outside")
    File.unlink(lease)
    File.symlink(outside, lease)
    error = assert_raises(Kitchen::UserError) { @cache.fetch(@catalog, @entry, token) }
    _(error.message).must_match(/Invalid box cache lease/)
    refute File.exist?(outside)

    File.rename(@cache.root, outside)
    File.symlink(outside, @cache.root)
    error = assert_raises(Kitchen::UserError) { @cache.release(digest, token) }
    _(error.message).must_match(/Invalid box cache directory/)
    assert File.symlink?(lease)
  end

  it "never creates a lock during release" do
    directory = File.join(@cache.root, @entry.fetch("sha256"))
    FileUtils.mkdir_p(File.join(directory, "leases"))
    error = assert_raises(Kitchen::UserError) { @cache.release(@entry.fetch("sha256"), SecureRandom.uuid) }
    _(error.message).must_match(/Cannot release cached box/)
    refute File.exist?(File.join(directory, "lock"))
  end

  it "rejects corrupt copies and keeps writes outside the manifest directory" do
    source_cache = Kitchen::Box::Cache.new(File.join(@source, "cache"))
    assert_raises(Kitchen::UserError) { source_cache.fetch(@catalog, @entry, SecureRandom.uuid) }
    refute File.exist?(source_cache.root)

    File.write(@archive, "bad")
    assert_raises(Kitchen::UserError) { @cache.fetch(@catalog, @entry, SecureRandom.uuid) }
    _(@cache.prune_plan.fetch(:removable)).must_be_empty
    _(File.read(@archive)).must_equal "bad"
  end

  it "reports a preview without changing either archive and requires --dry-run" do
    token = SecureRandom.uuid
    path = @cache.fetch(@catalog, @entry, token)
    @cache.release(@entry.fetch("sha256"), token)
    kitchen = File.expand_path("../../bin/kitchen", __dir__)
    output, stderr, status = Open3.capture3(RbConfig.ruby, kitchen, "box", "prune",
      "--cache", @cache.root, "--dry-run", "--json", chdir: @directory)

    assert status.success?, stderr
    _(JSON.parse(output).fetch("reclaimable_bytes")).must_equal 3
    _(File.read(path)).must_equal "box"
    _(File.read(@archive)).must_equal "box"
    _, _, status = Open3.capture3(RbConfig.ruby, kitchen, "box", "prune", "--cache", @cache.root, chdir: @directory)
    refute status.success?
  end
end

describe Kitchen::Box::Source do
  let(:driver_class) do
    Struct.new(:config) do
      include Kitchen::Box::Source
      public :box_source, :release_box_source, :validate_catalog_box
    end
  end

  it "resolves local paths without creating a cache lease" do
    Dir.mktmpdir do |directory|
      driver = driver_class.new({ box: "local.box", kitchen_root: directory })
      state = {}
      _(driver.box_source("parallels", state) { flunk "Unexpected checkpoint" }).must_equal File.join(directory, "local.box")
      driver.release_box_source(state)
      _(state).must_be_empty

      driver.config[:box] = { name: "bento/ubuntu-24.04" }
      _(assert_raises(Kitchen::ActionFailed) { driver.box_source("parallels", state) }.message).must_match(/exact version/)
    end
  end

  it "keeps a leased version on retry and selects the newer archive for a fresh instance" do
    Dir.mktmpdir do |directory|
      source = File.join(directory, "source")
      Dir.mkdir(source)
      manifest = File.join(source, "manifest.json")
      entries = %w{1.0 1.1}.map do |version|
        file = "#{version}.box"
        File.write(File.join(source, file), version)
        { "name" => "ubuntu", "version" => version, "provider" => "utm", "file" => file,
          "architecture" => Kitchen::Box::Catalog.host_architecture, "bytes" => version.bytesize,
          "sha256" => Digest::SHA256.hexdigest(version) }
      end
      File.write(manifest, JSON.generate(entries.first(1)))
      driver = driver_class.new({
        box: { name: "ubuntu", version_requirement: ">= 1.0, < 2" }, kitchen_root: directory,
        box_manifest: manifest, box_cache: File.join(directory, "cache")
      })
      state = {}
      first = driver.box_source("utm", state) {}
      File.write(manifest, JSON.generate(entries))
      _(driver.box_source("utm", state) { flunk "Unexpected checkpoint" }).must_equal first
      _(File.read(first)).must_equal "1.0"

      fresh = {}
      _(File.read(driver.box_source("utm", fresh) {})).must_equal "1.1"
      driver.release_box_source(state)
      driver.release_box_source(fresh)
      _(state).must_be_empty
      _(fresh).must_be_empty
    end
  end

  it "can destroy after a rejected cache placement without touching the source" do
    Dir.mktmpdir do |directory|
      box = { name: "bento/ubuntu-24.04", version: "202510.26.0" }
      digest = Digest::SHA256.hexdigest("box")
      source = File.join(directory, digest)
      FileUtils.mkdir_p(source)
      manifest = File.join(source, "manifest.json")
      entry = box.transform_keys(&:to_s).merge(
        "provider" => "parallels", "architecture" => Kitchen::Box::Catalog.host_architecture,
        "file" => "ubuntu.box", "bytes" => 3, "sha256" => digest
      )
      File.write(manifest, JSON.generate([entry]))
      File.write(File.join(source, "ubuntu.box"), "box")
      driver = driver_class.new({ box: box, kitchen_root: directory, box_manifest: manifest, box_cache: directory })
      state = {}

      error = assert_raises(Kitchen::ActionFailed) { driver.box_source("parallels", state) { flunk "Unexpected checkpoint" } }
      _(error.message).must_match(/outside the manifest directory/)
      _(assert_raises(Kitchen::ActionFailed) { driver.validate_catalog_box("parallels") }.message).must_equal error.message
      driver.release_box_source(state)
      _(state).must_be_empty
      _(Dir.children(source).sort).must_equal %w{manifest.json ubuntu.box}
    end
  end

  it "validates remote catalog selections without a request or cache write" do
    Dir.mktmpdir do |directory|
      box = { name: "bento/ubuntu-24.04", version: "202510.26.0" }
      source = File.join(directory, "source")
      Dir.mkdir(source)
      manifest = File.join(source, "manifest.json")
      cache = File.join(directory, "cache")
      File.write(manifest, JSON.generate([box.transform_keys(&:to_s).merge(
        "provider" => "parallels", "architecture" => Kitchen::Box::Catalog.host_architecture,
        "url" => "https://example.invalid/archive.box?token=private", "bytes" => 3,
        "sha256" => Digest::SHA256.hexdigest("box")
      )]))
      driver = driver_class.new({ box: box, kitchen_root: directory, box_cache: cache })
      Net::HTTP.expects(:new).never

      with_env("KITCHEN_BOX_MANIFEST" => "source/manifest.json") do
        _(driver.validate_catalog_box("parallels")).must_be_nil
        _(assert_raises(Kitchen::ActionFailed) { driver.validate_catalog_box("virtualbox") }.message).must_match(/No box matches/)
        File.write(cache, "not a directory")
        error = assert_raises(Kitchen::ActionFailed) { driver.validate_catalog_box("parallels") }
        _(error.message).must_include "Invalid box cache directory"
        _(File.read(cache)).must_equal "not a directory"
        File.unlink(cache)
      end
      refute File.exist?(cache)
    end
  end

  it "checkpoints a catalog lease before copying and reuses it until destroy" do
    Dir.mktmpdir do |directory|
      cache = Kitchen::Box::Cache.new(File.join(directory, "cache"))
      nas = File.join(directory, "nas")
      FileUtils.mkdir_p(nas)
      manifest = File.join(nas, "manifest.json")
      archive = File.join(nas, "ubuntu.box")
      File.write(archive, "box")
      entry = {
        "name" => "bento/ubuntu-24.04", "version" => "202510.26.0",
        "provider" => "parallels", "architecture" => Kitchen::Box::Catalog.host_architecture,
        "file" => "ubuntu.box", "bytes" => 3, "sha256" => Digest::SHA256.hexdigest("box")
      }
      File.write(manifest, JSON.generate([entry]))
      driver = driver_class.new({
        box: { name: entry.fetch("name"), version: entry.fetch("version") },
        kitchen_root: directory, box_manifest: "nas/manifest.json", box_cache: cache.root
      })
      state = {}

      _(driver.validate_catalog_box("parallels")).must_be_nil
      refute File.exist?(cache.root)
      path = driver.box_source("parallels", state) do
        _(state.fetch(:box_cache_lease).fetch(:digest)).must_equal entry.fetch("sha256")
        refute File.exist?(cache.root)
      end
      _(cache.prune_plan.fetch(:protected).first.fetch(:path)).must_equal path
      File.unlink(archive)
      _(assert_raises(Kitchen::ActionFailed) { driver.validate_catalog_box("parallels") }.message).must_match(/Cannot read box/)
      _(driver.box_source("parallels", state) { flunk "Unexpected checkpoint" }).must_equal path

      driver.config[:box_cache] = File.join(directory, "another-cache")
      _(assert_raises(Kitchen::ActionFailed) { driver.box_source("parallels", state) }.message).must_match(/Run kitchen destroy/)
      token = state.fetch(:box_cache_lease).fetch(:token)
      lease = File.join(File.dirname(path), "leases", token)
      File.expects(:unlink).with(lease).raises(Errno::EACCES)
      _(assert_raises(Kitchen::ActionFailed) { driver.release_box_source(state) }.message).must_match(/Cannot release cached box/)
      _(state.fetch(:box_cache_lease).fetch(:token)).must_equal token
      File.unstub(:unlink)
      driver.release_box_source(state)
      _(state).must_be_empty
      _(cache.prune_plan.fetch(:reclaimable_bytes)).must_equal 3
      _(assert_raises(Kitchen::ActionFailed) { driver.box_source("parallels", state) {} }.message).must_match(/Cannot read box/)
    end
  end
end
