#!/usr/bin/env bash
set -euo pipefail

# flutter-action extracts the Windows SDK ZIP with unzip from Git Bash.
if ! command -v unzip >/dev/null; then
  choco install unzip --version=6.0.0.20250209 --yes --no-progress
fi

# Verify the executable is visible in the same shell used by flutter-action.
unzip -v
