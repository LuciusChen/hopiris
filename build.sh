#!/bin/sh
set -eu
cd "$(dirname "$0")"
out="${1:-build}"
app="$out/Hopiris.app"
mkdir -p "$app/Contents/MacOS" "$out/module-cache"
cp Info.plist "$app/Contents/Info.plist"
mkdir -p "$app/Contents/Resources"
cp -R Resources/*.lproj "$app/Contents/Resources/"
cp Resources/AppIcon.icns Resources/MenuIcon.pdf "$app/Contents/Resources/"
xcrun swiftc -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macos13" -module-cache-path "$out/module-cache" -O Sources/*.swift -o "$app/Contents/MacOS/Hopiris"
identity=${DEVELOPER_ID_APPLICATION:-}
timestamp=--timestamp
if [ -z "$identity" ]; then
  # Use the same signing requirement across local updates so Keychain can recognize the app.
  identity=$(security find-identity -v -p codesigning | awk '/"Developer ID Application:/ { id=$2; n++ } END { if (n==1) print id }')
  timestamp=--timestamp=none
fi
if [ -n "$identity" ] && [ "$identity" != "-" ]; then
  codesign --force --options runtime "$timestamp" --sign "$identity" "$app"
  codesign --verify --strict -R='anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.13] exists' "$app"
else
  codesign --force --sign - "$app"
fi
codesign --verify --strict "$app"
