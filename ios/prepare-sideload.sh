#!/usr/bin/env bash
# On the packaging copy only, give sideloaders App Group entitlements to read
# after a --no-codesign build. No certificate or provisioning profile needed.
set -euo pipefail
app="${1:?Pass the packaging copy of Runner.app}"
extensions=("$app"/PlugIns/*.appex)
widget="$app/PlugIns/MiruShinWidgets.appex"
if [[ ${#extensions[@]} != 1 || "${extensions[0]}" != "$widget" || ! -d "$widget" ]]; then
  echo "Expected exactly one MiruShinWidgets extension" >&2
  exit 1
fi

read_key() { plutil -extract "$2" raw "$1/Info.plist"; }
group=$(read_key "$app" MiruShinAppGroup)
[[ "$group" == group.* && "$group" == "$(read_key "$widget" MiruShinAppGroup)" ]]
[[ "$(read_key "$widget" NSExtension.NSExtensionPointIdentifier)" == com.apple.widgetkit-extension ]]
[[ "$(read_key "$widget" CFBundleIdentifier)" == "$(read_key "$app" CFBundleIdentifier).widgets" ]]
for key in CFBundleVersion CFBundleShortVersionString; do
  [[ "$(read_key "$app" "$key")" == "$(read_key "$widget" "$key")" ]]
done

# Only independent IPAs can query installer handlers. Keep existing entries
# such as Discord, and make repeated preparation of the same copy idempotent.
queries=$(plutil -extract LSApplicationQueriesSchemes json -o - "$app/Info.plist")
for scheme in altstore altstore-classic sidestore livecontainer apple-magnifier feather; do
  if [[ "$queries" != *"\"$scheme\""* ]]; then
    plutil -insert LSApplicationQueriesSchemes -string "$scheme" -append "$app/Info.plist"
  fi
done

entitlements=$(mktemp)
trap 'rm -f "$entitlements"' EXIT
cp "$(dirname "$0")/Widgets/MiruShin.entitlements" "$entitlements"
/usr/libexec/PlistBuddy -c "Set :com.apple.security.application-groups:0 $group" "$entitlements"
for bundle in "$widget" "$app"; do
  codesign --force --sign - --timestamp=none --entitlements "$entitlements" "$bundle"
  codesign -d --xml --entitlements - "$bundle" | grep -Fq "<string>$group</string>"
done
