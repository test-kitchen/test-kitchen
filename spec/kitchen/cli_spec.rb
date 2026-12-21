#
# Author:: Tyler Ball (<tball@chef.io>)
#
# Copyright (C) 2015, Fletcher Nichol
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

require "kitchen/cli"
require "kitchen"

module Kitchen
  describe CLI do
    let(:cli) { CLI.new }

    before do
      @orig_env = ENV.to_hash
      @orig_logger = Kitchen.logger
    end

    after do
      Kitchen.logger = @orig_logger
      ENV.clear
      @orig_env.each do |k, v|
        ENV[k] = v
      end
    end

    describe "#initialize" do
      it "does not set logging config when environment variables are missing" do
        assert_equal Kitchen::DEFAULT_LOG_LEVEL, cli.config.log_level
        assert_equal Kitchen::DEFAULT_LOG_OVERWRITE, cli.config.log_overwrite
      end

      it "does set logging config when environment variables are present" do
        ENV["KITCHEN_LOG"] = "warn"
        ENV["KITCHEN_LOG_OVERWRITE"] = "false"

        assert_equal :warn, cli.config.log_level
        assert_equal false, cli.config.log_overwrite
      end
    end

    it "keeps the publish selector path, including an escaped status selector" do
      instance = stub(name: "status-ubuntu", cleanup!: nil)
      Config.any_instance.stubs(:instances).returns(Collection.new([instance]))
      instance.expects(:publish).twice
      instance.expects(:release_status).never

      capture_io { CLI.start(%w{publish status-ubuntu}) }
      capture_io { CLI.start(%w{publish -- status}) }
    end

    describe "publish status" do
      it "documents inspection under publish" do
        publish_help, = capture_io { CLI.start(%w{publish --help}) }
        status_help, = capture_io { CLI.start(%w{publish status --help}) }

        assert_includes publish_help, "kitchen publish status --help"
        assert_includes status_help, "publish status INSTANCE|REGEXP"
        assert_includes status_help, "--artifact-id"
      end

      let(:report) do
        {
          artifact: { id: "ami-0123456789abcdef0", type: "AMI", visibility: "private" },
          scan: { status: "completed", completed_at: "2026-12-10T11:34:44.598Z" },
          findings: [{
            id: "CVE-2026-1234", severity: "high", score: 6.6, score_source: "example",
            first_observed_at: "2026-12-10T11:28:33.198Z", updated_at: "2026-12-10T11:30:00Z",
            package_group: "dbus", affected_packages: ["dbus"], fixed_version: "1.2", fix_available: true
          }],
        }
      end

      it "prints the selected driver's report for the exact artifact" do
        instance = stub(name: "default-ubuntu-2404")
        Config.any_instance.stubs(:instances).returns(Collection.new([instance]))
        instance.expects(:release_status).with(report[:artifact][:id]).returns(report)

        output, = capture_io { CLI.start(%w{publish status default-ubuntu-2404 --artifact-id=ami-0123456789abcdef0}) }

        assert_includes output, "Scan: completed 2026-12-10T11:34:44.598Z"
        assert_includes output, "Upgrade dbus to 1.2."
        assert_includes output, "HIGH CVE-2026-1234 (6.6)"
      end

      it "outputs the ungrouped release report as JSON" do
        instance = stub(name: "default-ubuntu-2404")
        Config.any_instance.stubs(:instances).returns(Collection.new([instance]))
        instance.expects(:release_status).with(report[:artifact][:id]).returns(report)

        output, = capture_io { CLI.start(%w{publish status default-ubuntu-2404 --artifact-id=ami-0123456789abcdef0 --json}) }

        assert_equal report, JSON.parse(output, symbolize_names: true)
      end

      it "rejects ambiguous instance selectors before reading the report" do
        instances = %w{default-ubuntu default-debian}.map { |name| stub(name:) }
        Config.any_instance.stubs(:instances).returns(Collection.new(instances))
        instances.each { |instance| instance.expects(:release_status).never }

        capture_io do
          error = assert_raises(SystemExit) do
            CLI.start(%w{publish status default --artifact-id=ami-0123456789abcdef0})
          end
          _(error.status).must_equal 1
        end
      end
    end

    describe "snapshot export" do
      it "invokes the existing driver export command" do
        instance = stub(name: "default-ubuntu-2404")
        Config.any_instance.stubs(:instances).returns(Collection.new([instance]))
        instance.expects(:package_action)

        capture_io { CLI.start(%w{snapshot export default-ubuntu-2404}) }
      end

      it "rejects a selector that matches multiple instances before exporting" do
        ubuntu = stub(name: "default-ubuntu-2404")
        debian = stub(name: "default-debian-13")
        Config.any_instance.stubs(:instances).returns(Collection.new([ubuntu, debian]))
        ubuntu.expects(:package_action).never
        debian.expects(:package_action).never

        capture_io do
          error = assert_raises(SystemExit) { CLI.start(%w{snapshot export default}) }
          _(error.status).must_equal 1
        end
      end

      it "lists export in snapshot help" do
        out, _err = capture_io { CLI.start(%w{snapshot --help}) }

        _(out).must_include "snapshot export INSTANCE|REGEXP"
      end

      it "removes the old package entry point" do
        _(CLI.all_commands.key?("package")).must_equal false
      end
    end

    %i{build publish}.each do |command|
      it "runs #{command} for the selected instance" do
        instance = stub(name: "default-ubuntu", cleanup!: nil)
        instance.expects(command)
        cli.config.stubs(:instances).returns(stub(get: instance))

        cli.public_send(command, "default-ubuntu")
      end
    end

    describe "#update_config!" do
      it "can preserve existing log files for read-only commands" do
        logger = stub(log_overwrite: false)
        Kitchen.expects(:default_file_logger).with(nil, false).returns(logger)

        cli.send(:update_config!, log_overwrite: false)

        assert_equal false, cli.config.log_overwrite
        assert_equal logger, Kitchen.logger
      end
    end
  end
end
