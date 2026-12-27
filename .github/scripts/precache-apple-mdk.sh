#!/usr/bin/env bash
set -euo pipefail

readonly MDK_VERSION="0.36.0"
readonly MDK_SHA256="b5742718d348b2dbb2bb64282f021529e76ea5d8e22d664b4730960c5e24502a"
readonly MDK_SF_URL="https://sourceforge.net/projects/mdk-sdk/files/nightly/mdk-sdk-apple.tar.xz"
readonly MDK_GH_URL="https://github.com/wang-bin/mdk-sdk/releases/download/v${MDK_VERSION}/mdk-sdk-apple.tar.xz"
readonly MDK_SPEC_URL="https://cdn.cocoapods.org/Specs/5/1/3/mdk/${MDK_VERSION}/mdk.podspec.json"
readonly TEMP_DIR="${RUNNER_TEMP:-/tmp}"
readonly ARCHIVE="${TEMP_DIR}/mdk-sdk-apple-${MDK_VERSION}.tar.xz"
readonly SPEC_FILE="${TEMP_DIR}/mdk-${MDK_VERSION}.podspec.json"

cleanup() {
  rm -f "$ARCHIVE" "$SPEC_FILE"
}
trap cleanup EXIT

# fvp declares mdk as a versioned dependency from the CocoaPods registry.
# A clean install looks up both the framework and podspec under Release.
# Derive the versioned cache key from the exact registry spec.
echo "Downloading mdk ${MDK_VERSION} podspec"
curl -fL --retry 4 --retry-delay 2 --retry-all-errors \
  -o "$SPEC_FILE" "$MDK_SPEC_URL"

CACHE_METADATA=$(ruby -rcocoapods -e '
  spec = Pod::Specification.from_file(ARGV.fetch(0))
  abort "unexpected mdk podspec" unless spec.name == "mdk" && spec.version.to_s == ARGV.fetch(1)
  abort "unexpected mdk source URL" unless spec.source[:http] == ARGV.fetch(2)
  request = Pod::Downloader::Request.new(spec: spec, released: true)
  cache = Pod::Downloader::Cache.new(Pod::Config.instance.cache_root + "Pods")
  slug = request.slug
  puts [cache.root, (cache.root + slug), (cache.root + "Specs" + "#{slug}.podspec.json")].join("\t")
' "$SPEC_FILE" "$MDK_VERSION" "$MDK_SF_URL")
IFS=$'\t' read -r CACHE_ROOT CACHE_DIR SPEC_CACHE <<< "$CACHE_METADATA"

if [[ -z "$CACHE_ROOT" || "$CACHE_ROOT" != */Pods ||
      "$CACHE_DIR" != "$CACHE_ROOT"/Release/mdk/* ||
      "$SPEC_CACHE" != "$CACHE_ROOT"/Specs/Release/mdk/*.podspec.json ]]; then
  echo "ERROR: CocoaPods returned unsafe or unexpected mdk cache paths" >&2
  exit 1
fi

# The registry spec still points to a moving nightly. Only stage the
# matching GitHub release, verified before extracting anything.
framework="$CACHE_DIR/mdk-sdk/lib/mdk.xcframework"
mdk_framework_complete() {
  [[ -s "$framework/Info.plist" &&
     -s "$framework/ios-arm64/mdk.framework/mdk" &&
     -s "$framework/macos-arm64_x86_64/mdk.framework/mdk" ]]
}

if mdk_framework_complete && cmp -s "$SPEC_FILE" "$SPEC_CACHE" &&
   [[ "$(cat "$CACHE_DIR/.mirushin-sha256" 2>/dev/null)" == "$MDK_SHA256" ]]; then
  echo "mdk SDK already cached at $CACHE_DIR"
  exit 0
fi

echo "Downloading mdk SDK from $MDK_GH_URL"
curl --proto '=https' -fsSL --retry 4 --retry-delay 2 --retry-all-errors \
  --connect-timeout 20 --max-time 180 -o "$ARCHIVE" "$MDK_GH_URL"
printf '%s  %s\n' "$MDK_SHA256" "$ARCHIVE" | shasum -a 256 -c -

rm -rf "$CACHE_DIR"
rm -f "$SPEC_CACHE"
mkdir -p "$CACHE_DIR" "$(dirname "$SPEC_CACHE")"
tar xf "$ARCHIVE" -C "$CACHE_DIR"
if ! mdk_framework_complete; then
  echo "ERROR: incomplete Apple MDK framework" >&2
  exit 1
fi
printf '%s\n' "$MDK_SHA256" > "$CACHE_DIR/.mirushin-sha256"
cp "$SPEC_FILE" "$SPEC_CACHE"
echo "Cached mdk SDK and podspec at $CACHE_DIR"
