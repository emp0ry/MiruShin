#!/usr/bin/env bash
set -euo pipefail

sdk_root="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}"
if [[ -z "$sdk_root" || ! -d "$sdk_root" ]]; then
  echo "Android SDK directory is unavailable" >&2
  exit 1
fi

ndk_root="$sdk_root/ndk"
destination="$ndk_root/27.0.12077973"

has_r27() {
  local directory="$1"
  [[ -x "$directory/toolchains/llvm/prebuilt/linux-x86_64/bin/clang" ]] &&
    grep -Eq '^Pkg\.Revision[[:space:]]*=[[:space:]]*27\.0\.12077973[[:space:]]*$' \
      "$directory/source.properties"
}

if has_r27 "$destination"; then
  echo "Android NDK r27 is already installed"
  exit 0
fi

# Gradle's automatic NDK installation can encounter a truncated download.
# Use the official r27 archive and checksum from android/ndk releases.
url='https://dl.google.com/android/repository/android-ndk-r27-linux.zip'
sha1='5e5cd517bdb98d7e0faf2c494a3041291e71bdcc'

mkdir -p "$ndk_root"
staging="$(mktemp -d "$ndk_root/.mirushin-r27.XXXXXX")"
trap 'rm -rf -- "$staging"' EXIT
archive="$staging/ndk.zip"

for attempt in 1 2 3; do
  if curl --fail --silent --show-error --location --proto '=https' \
      --proto-redir '=https' --connect-timeout 15 --max-time 240 \
      --output "$archive" "$url?mirushin-attempt=$attempt" &&
      printf '%s  %s\n' "$sha1" "$archive" | sha1sum --check --status; then
    break
  fi
  echo "Android NDK r27 download or checksum check failed ($attempt/3)" >&2
  if (( attempt == 3 )); then
    exit 1
  fi
done

unzip -q "$archive" -d "$staging"
has_r27 "$staging/android-ndk-r27"
if [[ -e "$destination" ]]; then
  mv "$destination" "$staging/incomplete"
fi
mv "$staging/android-ndk-r27" "$destination"
echo "Installed and verified Android NDK r27"
