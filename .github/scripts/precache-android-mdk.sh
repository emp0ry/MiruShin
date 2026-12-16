#!/usr/bin/env bash
set -euo pipefail

# fvp skips its nightly download if FindMDK.cmake is already in place.
# Stage the same stable MDK release as the other native builds before Gradle
# configures any ABI, so parallel CMake jobs never share a partial extraction.
url='https://github.com/wang-bin/mdk-sdk/releases/download/v0.36.0/mdk-sdk-android.7z'
sha256='65f0fe508e01cd8781d9649445e534ef9a52ba1b97b8df45643fa9831dcc941c'
plugin=$(python3 - <<'PY'
import json
from pathlib import Path

plugins = json.loads(Path(".flutter-plugins-dependencies").read_text())["plugins"]["android"]
[fvp] = [plugin for plugin in plugins if plugin["name"] == "fvp"]
print(Path(fvp["path"]) / "android")
PY
)
if [[ ! -f "$plugin/CMakeLists.txt" || -e "$plugin/mdk-sdk" ]]; then
  echo "Expected a fresh fvp Android plugin after flutter pub get." >&2
  exit 1
fi

stage=$(mktemp -d "$plugin/.mdk.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
cd "$stage"
curl --proto '=https' --fail --silent --show-error --location \
  --retry 3 --retry-all-errors --connect-timeout 20 --max-time 180 \
  --output sdk.7z "$url"
printf '%s  sdk.7z\n' "$sha256" | shasum -a 256 -c -
seven_zip=$(command -v 7z || command -v 7zz)
"$seven_zip" x -y sdk.7z >/dev/null
test -s mdk-sdk/lib/cmake/FindMDK.cmake
for abi in arm64-v8a armeabi-v7a x86 x86_64; do
  test -s "mdk-sdk/lib/$abi/libmdk.so"
  test -s "mdk-sdk/lib/$abi/libffmpeg.so"
done
mv mdk-sdk "$plugin/"
