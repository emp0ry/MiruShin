#!/usr/bin/env bash
set -euo pipefail
if [[ $# != 3 || $(uname -sm) != 'Linux x86_64' ]]; then
  echo 'Use Linux x86_64. Arguments are source ZIP, SHA-256 and a new build directory.' >&2
  exit 2
fi
exec python3 "$(dirname "$0")/private_desktop.py" "$@"
