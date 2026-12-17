#!/usr/bin/env ruby
# frozen_string_literal: true

require "fileutils"
require "json"
require "tmpdir"

# kitchen-cinc invokes the Workstation CLI contract. Adapt the Go CLI's
# export to the local Chef Zero repository that these CI fixtures use.
command, policyfile, destination, *flags = ARGV
cinc = File.join(__dir__, "cinc")
# The Go CLI's embedded Ruby must not load the runner's Bundler setup.
cinc_env = ENV.keys.grep(/\A(?:BUNDLE.*|GEM_HOME|GEM_PATH|RUBYLIB|RUBYOPT|RUBYGEMS_GEMDEPS)\z/).to_h { |name| [name, nil] }
case command
when "install", "update"
  # The Go CLI resolves the fixture's local cookbooks from scratch on install.
  abort "Expected one Policyfile path" unless policyfile && destination.nil?

  exec cinc_env, cinc, "policy", "install", policyfile, "--output", policyfile.sub(/\.rb\z/, ".lock.json")
when "export"
  abort "Expected a Policyfile, destination and --force" unless policyfile && destination && flags == ["--force"]

  lockfile = policyfile.sub(/\.rb\z/, ".lock.json")
  policy = JSON.parse(File.read(lockfile))
  name = policy.fetch("name")
  revision = policy.fetch("revision_id")

  Dir.mktmpdir("cinc-policy-export") do |export_dir|
    unless system(cinc_env, cinc, "policy", "export", lockfile, export_dir)
      abort "Cinc could not export the Policyfile lock"
    end

    artifacts = File.join(destination, "cookbook_artifacts")
    FileUtils.mkdir_p(artifacts)
    policy.fetch("cookbook_locks").each do |cookbook, lock|
      source = File.join(export_dir, "cookbooks", "#{cookbook}-#{lock.fetch("dotted_decimal_identifier")}")
      target = File.join(artifacts, "#{cookbook}-#{lock.fetch("identifier")}")
      FileUtils.remove_entry(target) if File.exist?(target)
      FileUtils.cp_r(source, target)
    end

    %w{policies policy_groups}.each { |dir| FileUtils.mkdir_p(File.join(destination, dir)) }
    FileUtils.cp(File.join(export_dir, "policies", "#{name}-#{revision}.json"), File.join(destination, "policies"))
    FileUtils.cp(lockfile, destination)
    File.write(File.join(destination, "policy_groups", "local.json"),
      JSON.pretty_generate("policies" => { name => { "revision_id" => revision } }))
  end
else
  abort "Unsupported CI Policyfile command: #{command}"
end
