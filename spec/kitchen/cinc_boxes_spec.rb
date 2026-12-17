# Copyright 2026 Dan Webb
# SPDX-License-Identifier: Apache-2.0

require_relative "../spec_helper"
require "kitchen/box/cinc_boxes"

describe Kitchen::Box::CincBoxes do
  before do
    @origin = "https://boxes.example:8443"
    @options = { url: @origin, box: "test/linux", version: "1.2.3", token: "private-token", provider: "utm", architecture: "arm64" }
    @release = "/api/v2/box/test/linux/version/1.2.3"
    @upload = "/api/v2/upload/#{"a" * 64}"
    @endpoint = "/api/v1/box/test/linux"
    @payload = "a\x00b".b
    @checksum = Digest::SHA256.hexdigest(@payload)
    @archive = Tempfile.new("guest.box")
    @archive.binmode
    @archive.write(@payload)
    @archive.close
    @requests = []
    @replies = {}
    http = Net::HTTP.new("boxes.example", 8443)
    handler = method(:handle_request)
    http.define_singleton_method(:request) do |message, &block|
      handler.call(self, message, &block)
    end
    Net::HTTP.stubs(:new).with("boxes.example", 8443, optionally(:ENV)).returns(http)
  end

  after do
    @archive.unlink
  end

  def client(**options)
    Kitchen::Box::CincBoxes.new(**@options.merge(options))
  end

  def reply(method, path, body = {}, status: 200)
    @replies[[method, path]] = [status, body]
  end

  def handle_request(http, message)
    assert http.use_ssl?
    _(http.max_retries).must_equal 0
    key = [message.method, message.path]
    @requests << key
    _(http.verify_mode).must_equal OpenSSL::SSL::VERIFY_PEER unless message.path == @endpoint
    if message.path.start_with?("/api/v2/box")
      _(message["Authorization"]).must_equal "Bearer private-token"
    else
      _(message["Authorization"]).must_be_nil
    end
    if message.path == @upload
      _(http.read_timeout).must_be :>, 35 * 60
      _(message.content_type).must_equal "application/octet-stream"
      _(message.content_length).must_equal @payload.bytesize
      _(message.body).must_be_nil
      _(message.body_stream.read(1) + message.body_stream.read).must_equal @payload
    elsif message.body
      @bodies ||= {}
      @bodies[message.path] = JSON.parse(message.body)
    end
    status, body = @replies.fetch(key) { flunk "Unexpected registry call #{key.first}" }
    raise body if body.is_a?(Exception)

    response = Net::HTTPResponse::CODE_TO_OBJ.fetch(status.to_s).new("1.1", status.to_s, "test")
    data = body.is_a?(String) ? body : JSON.generate(body)
    response.define_singleton_method(:body) { data }
    response.define_singleton_method(:read_body) do |&writer|
      writer.call(data.byteslice(0, 1))
      writer.call(data.byteslice(1..))
    end
    yield response if block_given?
    response
  end

  def prepare(status = "unreleased", version: "1.2.3", providers: [])
    reply("POST", "/api/v2/boxes")
    reply("POST", "/api/v2/box/test/linux/versions", { version: version, status: status, providers: providers })
  end

  def upload(provider: "utm", architecture: "arm64", url: @origin + @upload)
    path = "#{@release}/provider/#{provider}/#{architecture}"
    reply("PUT", path)
    reply("GET", "#{path}/upload", { upload_path: url })
    reply("PUT", @upload)
    draft(providers: [{ name: provider, architecture: architecture, checksum_type: "sha256", checksum: @checksum }])
    reply("PUT", "#{@release}/release", { version: "1.2.3", status: "active" })
  end

  def draft(providers:)
    reply("GET", "/api/v2/box/test/linux", { versions: [{ version: "1.2.3", status: "unreleased", providers: providers }] })
  end

  def metadata(box: "test/linux", version: "1.2.3", status: "active", **attributes)
    artifact = { name: "utm", architecture: "arm64", checksum_type: "sha256", checksum: @checksum, url: "#{@origin}/archive" }
    release = { version: version, status: status, providers: [artifact.merge(attributes)] }
    reply("GET", @endpoint, { name: box, versions: [release] })
  end

  it "keeps the exact destination but shares a release key across variants and equivalent origins" do
    first = client(url: "https://BOXES.example:8443/")
    _(first.coordinates).must_equal [@origin, "test/linux", "1.2.3", "utm", "arm64"]
    _(first.release_key).must_equal client(provider: "virtualbox", architecture: "amd64").release_key
    _(first.release_key).wont_equal client(version: "1.2.4").release_key
    _(first.release_key).wont_equal client(url: "https://boxes.example").release_key
    _(first.inspect).wont_include @options[:token]
  end

  it "rejects unsafe settings before contacting the registry" do
    urls = [nil, "http://localhost", "#{@origin}/boxes", "#{@origin}?foo", "#{@origin}#bar",
      "https://secret@example.org", "https://example.org:99999"]
    urls.each do |url|
      assert_raises(Kitchen::ActionFailed) { client(url: url) }
    end
    invalid = [{ box: "bad/../linux" }, { version: "latest" }, { version: "1.2" }, { provider: "utm/other" },
      { architecture: "../amd64" }, { token: nil }, { token: "private-token\n" }]
    invalid.each do |options|
      assert_raises(Kitchen::ActionFailed) { client(**options) }
    end
    _(@requests).must_be_empty
  end

  it "rejects incomplete fingerprints before declaring or verifying a variant" do
    assert_raises(Kitchen::ActionFailed) { client.publish(@archive.path, active: false, checksum: nil) }
    assert_raises(Kitchen::ActionFailed) { client.verify_release(@checksum, nil) }
    assert_raises(Kitchen::ActionFailed) { client.verify_release(@checksum, 0) }
    _(@requests).must_be_empty
  end

  it "streams the exact variant, releases it and verifies the public download" do
    prepare
    upload(provider: "virtualbox", architecture: "amd64")
    metadata(name: "virtualbox", architecture: "amd64")
    reply("GET", "/archive", @payload)
    logs = []
    registry = client(provider: "virtualbox", architecture: "amd64")
    _(registry.prepare(resume: false)).must_equal "unreleased"
    result = registry.publish(@archive.path, active: false, checksum: @checksum) { |line| logs << line }
    _(result).must_equal @origin + @endpoint
    _(@requests).must_equal @replies.keys
    _(@bodies["/api/v2/boxes"]).must_equal({ "box" => { "username" => "test", "name" => "linux" } })
    _(@bodies["/api/v2/box/test/linux/versions"]).must_equal({ "version" => { "version" => "1.2.3" } })
    _(@bodies["#{@release}/provider/virtualbox/amd64"]).must_equal({
      "provider" => { "architecture" => "amd64", "checksum_type" => "sha256", "checksum" => @checksum },
    })
    _(logs.join).must_include "Uploading"
    _(logs.join).wont_include @options[:token]
    _(logs.join).wont_include @upload
  end

  it "only resumes the requested version in a known state" do
    prepare("active")
    assert_raises(Kitchen::ActionFailed) { client.prepare(resume: false) }
    prepare("unreleased", version: "1.2.4")
    assert_raises(Kitchen::ActionFailed) { client.prepare(resume: true) }
    prepare("revoked")
    assert_raises(Kitchen::ActionFailed) { client.prepare(resume: true) }
  end

  it "resumes only its own variant on an occupied draft" do
    prepare(providers: [{ name: "utm", architecture: "arm64" }])
    assert_raises(Kitchen::ActionFailed) { client.prepare(resume: false) }
    _(client.prepare(resume: true)).must_equal "unreleased"
    prepare(providers: [{ name: "virtualbox", architecture: "arm64" }])
    assert_raises(Kitchen::ActionFailed) { client.prepare(resume: true) }
  end

  it "does not release a draft with extra variants or different bytes" do
    own = { name: "utm", architecture: "arm64", checksum_type: "sha256", checksum: @checksum }
    upload
    [[own, { name: "virtualbox", architecture: "arm64" }], [own.merge(checksum: "f" * 64)]].each do |providers|
      draft(providers: providers)
      assert_raises(Kitchen::ActionFailed) { client.publish(@archive.path, active: false, checksum: @checksum) }
      _(@requests.last).must_equal ["GET", "/api/v2/box/test/linux"]
    end
    _(@requests).wont_include ["PUT", "#{@release}/release"]
  end

  it "refuses an oversized archive before requesting an upload grant" do
    File.stubs(:size).with(@archive.path).returns(32 * 1024**3 + 1)
    assert_raises(Kitchen::ActionFailed) { client.publish(@archive.path, active: false, checksum: @checksum) }
    _(@requests).must_be_empty
  end

  it "reconciles a lost release response by checking the retained archive without a second upload" do
    upload
    reply("PUT", "#{@release}/release", EOFError.new("connection lost"))
    assert_raises(Kitchen::ActionFailed) { client.publish(@archive.path, active: false, checksum: @checksum) }
    prepare("active")
    metadata(bytes: @payload.bytesize)
    reply("GET", "/archive", @payload)
    _(client.prepare(resume: true)).must_equal "active"
    _(client.publish(@archive.path, active: true, checksum: @checksum)).must_equal @origin + @endpoint
    _(@requests).must_equal @replies.keys
  end

  it "rejects unexpected upload URLs before sending any bytes" do
    urls = ["https://elsewhere.example#{@upload}", "https://boxes.example#{@upload}", "#{@origin}#{@upload}?x",
      "#{@origin}/other", "#{@origin}#{@upload}0", "http://boxes.example:8443#{@upload}", nil]
    urls.each do |url|
      upload(url: url)
      assert_raises(Kitchen::ActionFailed) { client.publish(@archive.path, active: false, checksum: @checksum) }
      _(@requests.last.first).must_equal "GET"
    end
  end

  it "does not repeat a failed grant, follow a redirect or release after upload failure" do
    upload
    [307, 503].each do |code|
      reply("PUT", @upload, "private-token", status: code)
      error = assert_raises(Kitchen::ActionFailed) { client.publish(@archive.path, active: false, checksum: @checksum) }
      _(error.message).must_include "HTTP #{code}"
      _(error.message).wont_include @upload
      _(error.message).wont_include @options[:token]
      _(@requests).must_equal @replies.keys.first(3)
      @requests.clear
    end
  end

  it "drops sensitive response bodies and connection errors" do
    ["private-token", [], OpenSSL::SSL::SSLError.new("private-token"), EOFError.new("private-token")].each do |body|
      reply("POST", "/api/v2/boxes", body)
      error = assert_raises(Kitchen::ActionFailed) { client.prepare(resume: false) }
      _(error.full_message).wont_include @options[:token]
    end
  end

  it "requires an exact public variant, checksum, byte count when provided, and registry origin" do
    changes = [{ box: "other/linux" }, { version: "1.2.4" }, { status: "unreleased" }, { name: "virtualbox" },
      { architecture: "amd64" }, { checksum_type: "md5" }, { checksum: "0" * 64 }, { bytes: 4 },
      { url: "https://other.example/archive" }]
    changes.each do |change|
      metadata(**change)
      assert_raises(Kitchen::ActionFailed) { client.verify_release(@checksum, @payload.bytesize) }
    end
  end

  it "fails on corrupt, short and long downloads even if metadata matches" do
    metadata
    ["abc", "a", @payload + "x"].each do |data|
      reply("GET", "/archive", data)
      assert_raises(Kitchen::ActionFailed) { client.verify_release(@checksum, @payload.bytesize) }
      _(@requests.last).must_equal ["GET", "/archive"]
    end
  end
end
