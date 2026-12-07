#!/usr/bin/env bash
set -euo pipefail

install_dir=$(mktemp -d "${RUNNER_TEMP}/cinc-cli.XXXXXX")
default_gems=$(ruby -rrubygems -e 'print Gem.default_dir')
export GEM_HOME="$install_dir"
export GEM_PATH="$install_dir:$default_gems"
gem install chef-cli --version 6.1.30 --no-document --clear-sources \
  --install-dir "$install_dir" --bindir "$install_dir/bin" --no-user-install \
  --source https://rubygems.cinc.sh --source https://rubygems.org

# Run the Policyfile CLI outside Test Kitchen's Bundler environment.
mkdir "$install_dir/wrapper"
cat > "$install_dir/wrapper/cinc-cli" <<'WRAPPER'
#!/usr/bin/env bash
set -euo pipefail

while IFS='=' read -r name _; do
  case "$name" in
    BUNDLE*|GEM_HOME|GEM_PATH|RUBYLIB|RUBYOPT|RUBYGEMS_GEMDEPS) unset "$name" ;;
  esac
done < <(env)

export GEM_HOME
GEM_HOME=$(cd "$(dirname "$0")/.." && pwd)
default_gems=$(ruby -rrubygems -e 'print Gem.default_dir')
export GEM_PATH="$GEM_HOME:$default_gems"
exec "$GEM_HOME/bin/cinc-cli" "$@"
WRAPPER
chmod +x "$install_dir/wrapper/cinc-cli"
printf '%s\n' "$install_dir/wrapper" >> "$GITHUB_PATH"
