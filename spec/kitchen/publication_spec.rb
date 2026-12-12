# SPDX-License-Identifier: Apache-2.0

require_relative "../spec_helper"
require "open3"
require "json"
require "yaml"

describe "Artifact publication across Kitchen invocations" do
  before do
    @root = Dir.mktmpdir
    @project = File.join(@root, "kitchen.yml")
    @driver = File.join(@root, "fixture.rb")
    File.write(@driver, <<~'DRIVER')
      require "kitchen/driver/dummy"

      class Kitchen::Driver::Dummy
        def publish(state)
          File.write("published", state.fetch(:my_id))
        end
      end
    DRIVER
    @config = %w{driver transport provisioner verifier}.to_h { |key| [key, { "name" => "dummy" }] }
    @config["platforms"] = [{ "name" => "local" }, { "name" => "other" }]
    @config["suites"] = [{ "name" => "demo" }]
  end

  after do
    FileUtils.remove_entry(@root)
  end

  def kitchen(*args)
    File.write(@project, YAML.dump(@config))
    env = { "KITCHEN_YAML" => @project, "KITCHEN_GLOBAL_YAML" => File.join(@root, "global.yml"),
            "KITCHEN_LOCAL_YAML" => File.join(@root, "local.yml"), "KITCHEN_LOG_OVERWRITE" => nil }
    Open3.capture3(env, RbConfig.ruby, "-I#{File.expand_path("../../lib", __dir__)}", "-r", @driver,
      File.expand_path("../../bin/kitchen", __dir__), *args, chdir: @root)
  end

  def state
    YAML.safe_load_file(File.join(@root, ".kitchen", "demo-local.yml"))
  end

  %w{pre_verify post_verify finally_verify}.each do |hook|
    it "blocks publication after failed #{hook} until the same source passes again" do
      assert kitchen("verify", "demo-local").last.success?
      source = state.fetch("my_id")
      @config["lifecycle"] = { hook => %Q{"#{RbConfig.ruby}" -e "exit 1"} }
      refute kitchen("verify", "demo-local").last.success?
      refute kitchen("publish", "demo-local").last.success?
      refute File.exist?(File.join(@root, "published"))
      assert_equal source, state.fetch("my_id")

      @config.delete("lifecycle")
      assert kitchen("verify", "demo-local").last.success?
      assert kitchen("publish", "demo-local").last.success?
      assert_equal source, File.read(File.join(@root, "published"))
    end
  end
end
