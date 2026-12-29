#!/usr/bin/env bash
set -euo pipefail

tools=$(find "$ANDROID_HOME/build-tools" -mindepth 1 -maxdepth 1 -type d | sort -V | tail -1)
# Public signing certificate of the v3.1.1 APK. Keep in sync with AndroidUpdateBridge.
signer=f09a3e1de4742ae892f1d15d065266ee984ca78f6d79dd681c438c6ba9bf7fbb
mkdir android-release
for abi in arm64-v8a armeabi-v7a x86_64; do
  apk="build/app/outputs/flutter-apk/app-$abi-release.apk"
  test -s "$apk"
  "$tools/apksigner" verify --print-certs "$apk" > "$RUNNER_TEMP/signer"
  actual=$(awk '/certificate SHA-256 digest:/ {print $NF}' "$RUNNER_TEMP/signer" | sort -u)
  test "$actual" = "$signer"

  "$tools/aapt" dump badging "$apk" > "$RUNNER_TEMP/badging"
  grep -F "package: name='com.emp0ry.mirushin'" "$RUNNER_TEMP/badging" | grep -F "versionName='$VERSION'"
  code=$(sed -n "s/^package: .*versionCode='\([0-9]*\)'.*/\1/p" "$RUNNER_TEMP/badging")
  # Every ABI must update the last universal v3.3.36 in place.
  test "$code" -gt 29976227

  unzip -Z1 "$apk" > "$RUNNER_TEMP/files"
  test "$(awk -F/ '/^lib\// {print $2}' "$RUNNER_TEMP/files" | sort -u)" = "$abi"
  for library in libflutter.so libapp.so; do
    grep -Fx "lib/$abi/$library" "$RUNNER_TEMP/files"
  done

  "$tools/aapt" dump xmltree "$apk" AndroidManifest.xml > "$RUNNER_TEMP/manifest"
  grep -F '"android.permission.REQUEST_INSTALL_PACKAGES"' "$RUNNER_TEMP/manifest"
  grep -E '"(com\.emp0ry\.mirushin)?\.AndroidUpdateFileProvider"' "$RUNNER_TEMP/manifest"
  grep -E '"(com\.emp0ry\.mirushin)?\.TvPlaybackService"' "$RUNNER_TEMP/manifest"
  grep -F '"android.permission.FOREGROUND_SERVICE"' "$RUNNER_TEMP/manifest"
  if grep -E 'permission\.FOREGROUND_SERVICE_' "$RUNNER_TEMP/manifest" | grep -vF '"android.permission.FOREGROUND_SERVICE_MEDIA_PLAYBACK"'; then
    echo "::error::The APK asks for another kind of foreground service."
    exit 1
  fi
  if [[ -n "${DISCORD:-}" ]]; then
    grep -Fx "lib/$abi/libdiscord_partner_sdk.so" "$RUNNER_TEMP/files"
    grep -Fx "lib/$abi/libmirushin_discord.so" "$RUNNER_TEMP/files"
    grep -F "com.discord.socialsdk.AuthenticationActivity" "$RUNNER_TEMP/manifest"
    grep -F "discord-1507695411635159110" "$RUNNER_TEMP/manifest"
    if grep -E "RECORD_AUDIO|BLUETOOTH_CONNECT|FOREGROUND_SERVICE_MICROPHONE|socialsdk\.ForegroundService" "$RUNNER_TEMP/manifest"; then
      echo "::error::The APK contains voice chat parts of the Discord SDK."
      exit 1
    fi
  fi
  cp "$apk" "android-release/$APP_NAME-android-v$VERSION-$abi.apk"
done
