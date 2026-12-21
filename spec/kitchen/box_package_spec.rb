# Copyright 2026 Dan Webb
# SPDX-License-Identifier: Apache-2.0

require_relative "../spec_helper"
require "kitchen/box/package"

describe Kitchen::Box::Package do
  before do
    @directory = Dir.mktmpdir
    @output = File.join(@directory, "guest.box")
    @package = Kitchen::Box::Package.new(@output, provider: "virtualbox", architecture: "arm64")
  end

  after do
    FileUtils.remove_entry(@directory)
  end

  it "discards an incomplete archive when the runner returns false" do
    runner = lambda do |_command, _flags, archive, *|
      File.write(archive, "partial archive")
      false
    end

    error = assert_raises(Kitchen::ActionFailed) { @package.publish(runner: runner) { ["guest.utm"] } }
    _(error.message).must_include "tar failed"
    _(Dir.children(@directory)).must_be_empty
  end

  it "publishes the staged archive with provider and architecture metadata and removes the staging directory" do
    runner = lambda do |command, flags, archive, change_directory, directory, separator, *names|
      _([command, flags, change_directory, separator]).must_equal ["/usr/bin/tar", "-cf", "-C", "--"]
      _(names).must_equal %w{metadata.json box.ovf disk.vmdk}
      _(JSON.parse(File.read(File.join(directory, "metadata.json")))).must_equal({ "provider" => "virtualbox", "architecture" => "arm64" })
      _(File.read(File.join(directory, "box.ovf"))).must_equal "descriptor"
      refute File.exist?(@output)
      File.write(archive, "archive")
    end

    path = @package.publish(runner: runner) do |stage|
      File.write(File.join(stage, "box.ovf"), "descriptor")
      File.write(File.join(stage, "disk.vmdk"), "disk")
      %w{box.ovf disk.vmdk}
    end

    _(path).must_equal @output
    _(File.binread(path)).must_equal "archive"
    _(File.stat(path).mode & 0o777).must_equal 0o600 unless Gem.win_platform?
    _(Dir.children(@directory)).must_equal ["guest.box"]
  end

  it "rejects explicit false from the final check but accepts nil" do
    runner = ->(_command, _flags, archive, *) { File.write(archive, "archive") }
    assert_raises(Kitchen::ActionFailed) do
      @package.publish(runner: runner, before_publish: -> { false }) { ["guest.utm"] }
    end
    assert_empty Dir.children(@directory)
    @package.publish(runner: runner, before_publish: -> { nil }) { ["guest.utm"] }
    assert_equal ["guest.box"], Dir.children(@directory)
  end

  it "rejects a blank exported VM architecture" do
    error = assert_raises(Kitchen::ActionFailed) do
      Kitchen::Box::Package.new(@output, provider: "utm", architecture: " ")
    end

    _(error.message).must_match(/requires the exported VM architecture/)
    _(Dir.children(@directory)).must_be_empty
  end

  it "refuses an existing destination before exporting" do
    File.write(@output, "existing")
    error = assert_raises(Kitchen::ActionFailed) do
      @package.publish(runner: ->(*) { flunk "Unexpected archive build" }) { flunk "Unexpected export" }
    end

    _(error.message).must_match(/Package already exists/)
    _(File.read(@output)).must_equal "existing"
  end

  it "preserves a destination created during export and removes the staging directory" do
    runner = lambda do |_command, _flags, archive, *|
      File.write(archive, "archive")
      File.write(@output, "other writer")
    end
    error = assert_raises(Kitchen::ActionFailed) { @package.publish(runner: runner) { ["guest.pvm"] } }

    _(error.message).must_match(/Package already exists/)
    _(File.read(@output)).must_equal "other writer"
    _(Dir.children(@directory)).must_equal ["guest.box"]
  end

  it "runs the final driver check after archiving and before publishing" do
    staged_archive = nil
    runner = lambda do |_command, _flags, archive, *|
      File.write(archive, "archive")
      staged_archive = archive
    end
    before_publish = lambda do
      _(File.read(staged_archive)).must_equal "archive"
      refute File.exist?(@output)
      raise Kitchen::ActionFailed, "Source VM changed during export"
    end

    error = assert_raises(Kitchen::ActionFailed) do
      @package.publish(runner: runner, before_publish: before_publish) { ["guest.pvm"] }
    end

    _(error.message).must_equal "Source VM changed during export"
    _(Dir.children(@directory)).must_be_empty
  end

  it "does not publish a partial archive when archive creation fails" do
    runner = lambda do |_command, _flags, archive, *|
      File.write(archive, "partial")
      raise Kitchen::ActionFailed, "Archive command failed"
    end
    error = assert_raises(Kitchen::ActionFailed) { @package.publish(runner: runner) { ["guest.pvm"] } }

    _(error.message).must_equal "Archive command failed"
    _(Dir.children(@directory)).must_be_empty
  end

  it "rejects payload names outside the staging directory and reserved metadata" do
    %w{../guest.pvm metadata.json}.each do |name|
      error = assert_raises(Kitchen::ActionFailed) do
        @package.publish(runner: ->(*) { flunk "Unexpected archive build" }) { [name] }
      end
      _(error.message).must_match(/top-level names/)
    end
    _(Dir.children(@directory)).must_be_empty
  end
end
