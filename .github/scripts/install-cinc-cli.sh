#!/usr/bin/env bash
set -euo pipefail

version=v0.30.0
case "$(uname -s)/$(uname -m)" in
  Linux/x86_64) platform=linux_amd64; sha=587e0f74f517d01f521e9064c164b12bf377218279f7e0c5fe953fa29039a2c6 ;;
  Darwin/arm64) platform=darwin_arm64; sha=bf97db44f4c2bc0ed2fdf81f9a24215691cf70496e985c63e51040ed1ba42e27 ;;
  Darwin/x86_64) platform=darwin_amd64; sha=a94ec10c5602c86b0354510d31a429c8e4663337598efeec2cc1169cb71e892e ;;
  *) echo "Unsupported Cinc CLI platform: $(uname -s)/$(uname -m)" >&2; exit 1 ;;
esac

asset="cinc_${version}_${platform}"
install_dir=$(mktemp -d "${RUNNER_TEMP}/cinc-cli.XXXXXX")
archive="$install_dir/$asset.tar.gz"
curl --fail --silent --show-error --location --retry 3 \
  "https://github.com/cinc-project/cinc-cli/releases/download/$version/$asset.tar.gz" \
  --output "$archive"
printf '%s  %s\n' "$sha" "$archive" | shasum -a 256 --check
tar -xzf "$archive" -C "$install_dir"
mv "$install_dir/$asset/cinc" "$install_dir/cinc"
cp "$(dirname "$0")/cinc-cli-policyfile.rb" "$install_dir/cinc-cli"
chmod +x "$install_dir/cinc-cli"
printf '%s\n' "$install_dir" >> "$GITHUB_PATH"
