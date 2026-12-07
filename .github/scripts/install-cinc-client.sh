#!/usr/bin/env bash
set -euo pipefail

curl --fail --silent --show-error --location --retry 3 https://omnitruck.cinc.sh/install.sh |
  sudo bash -s -- -P cinc -v 19

if [[ "$(uname -s)" == Darwin && ! -x /opt/homebrew/bin/gmkdir ]]; then
  sudo ln -s /bin/mkdir /opt/homebrew/bin/gmkdir
fi
