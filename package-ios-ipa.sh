#!/usr/bin/env bash
#
# Build an unsigned iOS .ipa locally on macOS, mirroring .github/workflows/build-ios.yml.
#
# No developer identity is required. Ad hoc signatures carry the widget App Group
# for sideloading tools (AltStore/SideStore, etc.) that re-sign on install.
#
# Usage:
#   ./package-ios-ipa.sh           # build + package
#   ./package-ios-ipa.sh --gen     # also regenerate envied sources (env.g.dart)
#   ./package-ios-ipa.sh --clean   # flutter clean before building
#
set -euo pipefail

APP_NAME="MiruShin"
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT_DIR"

GEN_ENV=false
DO_CLEAN=false
for arg in "$@"; do
  case "$arg" in
    --gen) GEN_ENV=true ;;
    --clean) DO_CLEAN=true ;;
    -h|--help)
      grep '^#' "$0" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *) echo "Unknown option: $arg" >&2; exit 2 ;;
  esac
done

# Sanity checks
if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "ERROR: iOS builds require macOS." >&2
  exit 1
fi
if ! command -v flutter >/dev/null 2>&1; then
  echo "ERROR: 'flutter' not found in PATH." >&2
  exit 1
fi
if [[ ! -f .env ]]; then
  echo "ERROR: .env is missing. It is gitignored; create it with at least:" >&2
  echo "  MODULE_LIBRARY_URL=<url>" >&2
  exit 1
fi

# No-codesign xcconfig (restored on exit so the tree stays clean)
XCCONFIG="ios/Flutter/Release.xcconfig"
BACKUP="$(mktemp)"
cp "$XCCONFIG" "$BACKUP"
restore_xcconfig() {
  cp "$BACKUP" "$XCCONFIG"
  rm -f "$BACKUP"
}
trap restore_xcconfig EXIT

{
  echo ""
  echo "CODE_SIGN_ENTITLEMENTS="
  echo "DEVELOPMENT_TEAM="
  echo "PROVISIONING_PROFILE_SPECIFIER="
  echo "CODE_SIGN_STYLE=Manual"
} >> "$XCCONFIG"

# Build
if [[ "$DO_CLEAN" == true ]]; then
  echo "==> flutter clean"
  flutter clean
fi

echo "==> flutter pub get"
flutter pub get

if [[ "$GEN_ENV" == true || ! -f lib/core/env/env.g.dart ]]; then
  echo "==> Generating envied sources (build_runner)"
  dart run build_runner build --delete-conflicting-outputs
fi

echo "==> Building the independent iOS release"
# Xcode 27 no longer accepts the legacy iOS 13 deployment target.
if [[ "$(xcodebuild -version | awk '/^Xcode / {print int($2)}')" -ge 27 ]]; then
  export FLUTTER_XCODE_IPHONEOS_DEPLOYMENT_TARGET="${FLUTTER_XCODE_IPHONEOS_DEPLOYMENT_TARGET:-15.1}"
fi
flutter build ios --release --dart-define=MIRUSHIN_DISTRIBUTION=ios-independent --no-codesign

# Package
VERSION="$(grep '^version:' pubspec.yaml | awk '{print $2}' | cut -d'+' -f1)"
APP_PATH="build/ios/iphoneos/Runner.app"
if [[ ! -d "$APP_PATH" ]]; then
  echo "ERROR: iOS app not found at $APP_PATH" >&2
  ls -la build/ios/iphoneos || true
  exit 1
fi

OUT_DIR="$ROOT_DIR/dist"
mkdir -p "$OUT_DIR"
IPA_PATH="$OUT_DIR/${APP_NAME}-ios-v${VERSION}.ipa"

WORK="$(mktemp -d)"
mkdir -p "$WORK/Payload"
cp -R "$APP_PATH" "$WORK/Payload/"
bash ios/prepare-sideload.sh "$WORK/Payload/Runner.app"
rm -f "$IPA_PATH"
( cd "$WORK" && zip -qr "$IPA_PATH" Payload )
rm -rf "$WORK"

echo ""
echo "==> Done."
echo "IPA: $IPA_PATH ($(du -h "$IPA_PATH" | cut -f1))"
