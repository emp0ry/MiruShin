#!/usr/bin/env bash
set -euo pipefail

scanner="${GITLEAKS_BIN:-gitleaks}"
case "${1:-}" in
  tree)
    directory="$(mktemp -d)"
    trap 'rm -rf -- "$directory"' EXIT
    git archive HEAD | tar -xf - -C "$directory"
    "$scanner" dir --config .gitleaks.toml --redact=100 --no-banner "$directory"
    ;;
  history)
    "$scanner" git --redact=100 --no-banner --log-opts=--all
    ;;
  release)
    test -d "${2:?Provide a directory of unpacked or packaged release files}"
    "$scanner" dir --config .gitleaks.toml --redact=100 --no-banner --max-archive-depth=3 "$2"
    ;;
  *)
    printf '%s\n' 'Usage: scan-secrets.sh tree|history|release [directory]' >&2
    exit 2
    ;;
esac
