lib = File.expand_path("lib", __dir__)
$LOAD_PATH.unshift(lib) unless $LOAD_PATH.include?(lib)
require "kitchen/version"
require "English"

Gem::Specification.new do |gem|
  gem.name          = "test-kitchen"
  gem.version       = Kitchen::VERSION
  gem.license       = "Apache-2.0"
  gem.authors       = ["Fletcher Nichol"]
  gem.email         = ["fnichol@nichol.ca"]
  gem.description   = "Test Kitchen is an integration tool for developing " \
                      "and testing infrastructure code and software on " \
                      "isolated target platforms."
  gem.summary       = gem.description
  gem.homepage      = "https://kitchen.ci/"

  # The gemfile and gemspec are necessary for appbundler in ChefDK / Workstation
  gem.files         = %w{LICENSE test-kitchen.gemspec Gemfile Rakefile} + Dir.glob("{bin,lib,templates,support}/**/*")
  gem.executables   = %w{kitchen}
  gem.require_paths = ["lib"]

  gem.required_ruby_version = ">= 3.4"

  gem.add_dependency "activesupport",      ">= 7.2", "< 9.0"
  gem.add_dependency "bcrypt_pbkdf",       "~> 1.0" # ed25519 ssh key support
  gem.add_dependency "chef-utils",         ">= 16.4.35"
  gem.add_dependency "csv",                "~> 3.3"
  gem.add_dependency "ed25519",            "~> 1.3" # ed25519 ssh key support
  gem.add_dependency "irb",                "~> 1.15"
  gem.add_dependency "mixlib-install",     ">= 3.6", "< 5.0" # allow Cinc's mixlib-install 4.x fork
  gem.add_dependency "mixlib-shellout",    ">= 1.2", "< 4.0"
  gem.add_dependency "net-http",           ">= 0.2", "< 1.0"
  gem.add_dependency "net-scp",            ">= 1.1", "< 5.0"
  gem.add_dependency "net-ssh",            ">= 2.9", "< 8.4"
  gem.add_dependency "net-ssh-gateway",    ">= 1.2", "< 3.0" # pinning until we can confirm 3+ works
  gem.add_dependency "philiprehberger-log_filter", "~> 0.7.0"
  gem.add_dependency "ostruct",            "~> 0.6"
  gem.add_dependency "ratatui_ruby",       "~> 1.5.2"
  gem.add_dependency "syslog",             "~> 0.3"
  gem.add_dependency "thor",               ">= 0.19", "< 2.0"
  # Chef Forked versions with additional fixes since no one is maintaining them upstream
  gem.add_dependency "chef-winrm",         ">= 2.5.0", "< 3.0"
  gem.add_dependency "chef-winrm-elevated", ">= 1.0", "< 2.0"
  gem.add_dependency "chef-winrm-fs", ">= 1.0", "< 2.0"
end
