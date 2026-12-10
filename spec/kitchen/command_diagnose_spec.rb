#
# Author:: Fletcher Nichol (<fnichol@nichol.ca>)
#
# Copyright (C) 2013, Fletcher Nichol
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#    https://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

require_relative "../spec_helper"

require "open3"
require "stringio"
require "tmpdir"
require "yaml"
require "kitchen"
require "kitchen/driver/dummy"

require "kitchen/command/diagnose"
require "kitchen/errors"

describe Kitchen::Command::Diagnose do
  let(:config) do
    mock("config").tap do |config|
      config.stubs(:instances).raises(Kitchen::UserError, "bad config")
    end
  end

  let(:command) do
    Kitchen::Command::Diagnose.new(
      ["all"], { all: true }, config: config, shell: mock("shell")
    )
  end

  it "returns structured error data for instance load failures" do
    stdout, = capture_io { command.call }
    result = YAML.safe_load(stdout, permitted_classes: [Symbol], aliases: true)
    error = result["instances"]["error"]

    _(error["exception"]).must_match(/Kitchen::UserError/)
    _(error["message"]).must_equal "bad config"
    _(error["backtrace"]).must_be_kind_of Array
  end

  it "filters configured and computed values by exact plugin paths" do
    Dir.mktmpdir do |root|
      filename = File.join(root, "kitchen.yml")
      File.write(filename, <<~YAML)
        driver:
          name: dummy
          password: fake-password
          profile: staging
          credentials:
            opaque: fake-configured-value
            source: environment
          opaque: safe-sibling
        provisioner: dummy
        transport:
          name: dummy
        verifier:
          name: dummy
        platforms:
          - name: test
        suites:
          - name: default
      YAML
      Kitchen::Driver::Dummy.stubs(:sensitive_config_paths).returns(["credentials.opaque"])
      fake_driver = Kitchen::Driver::Dummy.new
      fake_driver.stubs(:diagnose).returns(
        password: "fake-password", profile: "staging", opaque: "safe-sibling",
        credentials: { opaque: "fake-resolved-value", source: "environment", fingerprint: "abcd" }
      )
      Kitchen::Driver.stubs(:for_plugin).returns(fake_driver)
      loader = Kitchen::Loader::YAML.new(project_config: filename, process_global: false)
      config = Kitchen::Config.new(loader:, kitchen_root: root)
      config.stubs(:new_instance_logger).returns(Kitchen::Logger.new(stdout: StringIO.new))
      command = Kitchen::Command::Diagnose.new(
        ["all"], { all: true }, config:, loader:, shell: mock("shell")
      )

      stdout, = capture_io { command.call }
      result = YAML.safe_load(stdout, permitted_classes: [Symbol], aliases: true)
      configured = result.dig("loader", "project_config", "raw_data", "driver")
      computed = result.dig("instances", "default-test", "driver")

      [configured, computed].each do |driver|
        _(driver.values_at("profile", "opaque", "password")).must_equal %w{staging safe-sibling ******}
        _(driver.fetch("credentials").values_at("source", "opaque")).must_equal %w{environment ******}
      end
      _(computed.dig("credentials", "fingerprint")).must_equal "abcd"
      _(loader.read.dig(:driver, :credentials, :opaque)).must_equal "fake-configured-value"
      _(fake_driver.diagnose.dig(:credentials, :opaque)).must_equal "fake-resolved-value"
      %w{fake-password fake-configured-value fake-resolved-value}.each { |secret| _(stdout).wont_include secret }

      loader_only = Kitchen::Command::Diagnose.new(
        [], { loader: true, instances: false }, loader:, shell: mock("shell")
      )
      output, = capture_io { loader_only.call }
      _(YAML.safe_load(output).dig("loader", "combined_config", "raw_data", "driver", "credentials", "opaque")).must_equal "******"
    end
  end

  it "filters declared paths under symbol keys without editing the loaded configuration" do
    Dir.mktmpdir do |root|
      filename = File.join(root, "kitchen.yml")
      File.write(filename, <<~YAML)
        :driver:
          :name: dummy
          credentials:
            opaque: fake-root-credential
          opaque: safe-sibling
        :suites:
          - name: default
            :driver:
              credentials:
                opaque: fake-suite-credential
      YAML
      Kitchen::Driver::Dummy.stubs(:sensitive_config_paths).returns(["credentials.opaque"])
      loader = Kitchen::Loader::YAML.new(project_config: filename, process_global: false)
      command = Kitchen::Command::Diagnose.new([], { loader: true }, loader:, shell: mock("shell"))

      stdout, = capture_io { command.call }
      configured = YAML.safe_load(stdout).dig("loader", "project_config", "raw_data")

      _(configured.dig("driver", "credentials", "opaque")).must_equal "******"
      _(configured.dig("suites", 0, "driver", "credentials", "opaque")).must_equal "******"
      _(configured.dig("driver", "opaque")).must_equal "safe-sibling"
      _(loader.read.dig(:driver, :credentials, :opaque)).must_equal "fake-root-credential"
      _(stdout).wont_match(/fake-(?:root|suite)-credential/)
    end
  end

  it "filters declarations for the default plugin in an unnamed section" do
    Dir.mktmpdir do |root|
      filename = File.join(root, "kitchen.yml")
      File.write(filename, "driver: { credentials: { opaque: fake-default-credential } }\n")
      Kitchen::Driver::Dummy.stubs(:sensitive_config_paths).returns(["credentials.opaque"])
      loader = Kitchen::Loader::YAML.new(project_config: filename, process_global: false)
      command = Kitchen::Command::Diagnose.new([], { loader: true }, loader:, shell: mock("shell"))

      stdout, = capture_io { command.call }
      parsed = YAML.safe_load(stdout)
      %w{project_config combined_config}.each do |section|
        _(parsed.dig("loader", section, "raw_data", "driver", "credentials", "opaque")).must_equal "******"
      end
      _(stdout).wont_include "fake-default-credential"
    end
  end

  it "keeps the diagnose schema when a short value appears in its field names" do
    Kitchen.register_secret("d")
    loader = stub(diagnose: { project_config: { raw_data: { profile: "qa" } }, combined_config: {} })
    instance = stub(name: "target", diagnose: { driver: { profile: "qa" } })
    config = stub(instances: [instance])
    command = Kitchen::Command::Diagnose.new(
      ["all"], { loader: true, instances: true }, config:, loader:, shell: mock("shell")
    )

    stdout, = capture_io { command.call }
    parsed = YAML.safe_load(stdout)

    _(parsed.dig("loader", "project_config", "raw_data", "profile")).must_equal "qa"
    _(parsed.fetch("loader").fetch("combined_config")).must_equal({})
    _(parsed.dig("instances", "target", "driver", "profile")).must_equal "qa"
  ensure
    Kitchen::Redaction.reset
  end

  it "filters registered instance names used as keys in diagnose YAML" do
    Kitchen.register_secret("fake-dynamic-instance")
    instance = stub(name: "fake-dynamic-instance", diagnose: { platform: "example.test" })
    config = stub(instances: [instance])
    command = Kitchen::Command::Diagnose.new(
      ["all"], { instances: true }, config:, shell: mock("shell")
    )

    stdout, = capture_io { command.call }

    _(stdout).wont_include "fake-dynamic-instance"
    _(YAML.safe_load(stdout).dig("instances", "******", "platform")).must_equal "example.test"
  ensure
    Kitchen::Redaction.reset
  end

  it "preserves the command exit status for an undefined YAML alias" do
    Dir.mktmpdir do |root|
      filename = File.join(root, "kitchen.yml")
      File.write(filename, "driver: *fake-secret-alias\n")
      env = {
        "KITCHEN_YAML" => filename,
        "KITCHEN_LOCAL_YAML" => File.join(root, "absent-local.yml"),
        "KITCHEN_GLOBAL_YAML" => File.join(root, "absent-global.yml"),
      }
      bin = File.expand_path("../../bin/kitchen", __dir__)
      _, stderr, status = Open3.capture3(env, Gem.ruby, *cli_coverage_arguments, bin, "list", chdir: root)

      _(status.exitstatus).must_equal 1
      _(stderr).must_include filename
      _(stderr).wont_include "fake-secret-alias"

      stdout, _, status = Open3.capture3(env, Gem.ruby, *cli_coverage_arguments, bin,
        "diagnose", "--loader", "--no-instances", chdir: root)

      _(status.exitstatus).must_equal 0
      error = YAML.safe_load(stdout).dig("loader", "project_config", "raw_data", "error")
      _(error.fetch("raw_file")).must_equal Kitchen::Redaction::OMITTED
      _(stdout).wont_include "fake-secret-alias"
    end
  end

  it "preserves the configuration filename and parse location without dumping the source" do
    Dir.mktmpdir do |root|
      filename = File.join(root, "kitchen.yml")
      File.write(filename, "unlabelled: fake-file-contents\ninvalid: [\n")
      loader = Kitchen::Loader::YAML.new(project_config: filename, process_global: false)
      command = Kitchen::Command::Diagnose.new(
        [], { loader: true }, loader:, shell: mock("shell")
      )

      stdout, = capture_io { command.call }
      result = YAML.safe_load(stdout, aliases: true)
      project = result.dig("loader", "project_config")
      _(project.fetch("filename")).must_equal filename
      _(project.dig("raw_data", "error", "message")).must_match(/line \d+, column \d+/)
      _(project.dig("raw_data", "error", "raw_file")).must_equal Kitchen::Redaction::OMITTED
      _(stdout).wont_include "fake-file-contents"

      File.write(filename, '<% raise "fake-raw-erb-error" %>')
      error = _ { loader.read }.must_raise Kitchen::UserError
      _(error.message).must_include "Error parsing ERB content in #{filename} at line 1"
      _(error.message).wont_include "fake-raw-erb-error"
      _(error.original).must_be_nil
      _(error.cause).must_be_nil
    end
  end
end
