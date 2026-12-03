source "https://rubygems.org"

gemspec

group :test do
  gem "rake"
  gem "rb-readline"
  gem "aruba",     ">= 0.11", "< 3.1"
  gem "countloc",  "~> 0.4"
  gem "cucumber",  ">= 9.2", "< 13"
  gem "fakefs",    "~> 3.0"
  # FakeFS loads IRB, whose Windows Reline backend requires Fiddle on Ruby 4.
  gem "fiddle", platforms: :windows
  gem "maruku",    "~> 0.7"
  gem "minitest",  "~> 6.0", "< 6.2"
  gem "mocha",     "~> 3.0"
  gem "simplecov", "~> 1.0", require: false
  gem "yard",      "~> 0.9"
end

# Acceptance-suite gems live in Gemfile.integration.

group :linting do
  gem "cookstyle", "~> 9.0"
end
