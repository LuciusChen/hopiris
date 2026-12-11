#!/bin/sh
set -eu
cd "$(dirname "$0")"
release=false
if [ "${1:-}" = "--release" ]; then
  shift
  release=true
  : "${NOTARY_PROFILE:?Set NOTARY_PROFILE to an existing notarytool keychain profile}"
  export DEVELOPER_ID_APPLICATION="${DEVELOPER_ID_APPLICATION:-Developer ID Application}"
fi
out=${1:-build}
./build.sh "$out"
out=$(cd "$out" && pwd)
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)
filename="Hopiris-$version-macOS-$(uname -m).dmg"
stage=$(mktemp -d "$out/.package.XXXXXX")
mountpoint="$stage/mounted"
mounted=false
cleanup() {
  if "$mounted"; then hdiutil detach -quiet "$mountpoint" || return; fi
  rm -rf "$stage"
}
trap cleanup EXIT
volume="$stage/Hopiris"
mkdir -p "$volume/Source"
ditto "$out/Hopiris.app" "$volume/Hopiris.app"
ln -s /Applications "$volume/Applications"
cp -R Sources Resources Artwork Tests Info.plist LICENSE NOTICE README.md README.zh-CN.md build.sh package-dmg.sh "$volume/Source/"
project=Hopiris.xcodeproj
schemes=xcshareddata/xcschemes
mkdir -p "$volume/Source/$project/$schemes"
cp "$project/project.pbxproj" "$volume/Source/$project/"
cp "$project/$schemes/Hopiris.xcscheme" "$volume/Source/$project/$schemes/"

hdiutil create -quiet -fs HFS+ -volname Hopiris -srcfolder "$volume" -format ULMO "$stage/$filename"
mkdir "$mountpoint"
hdiutil attach -quiet -readonly -nobrowse -mountpoint "$mountpoint" "$stage/$filename"
mounted=true
codesign --verify --deep --strict "$mountpoint/Hopiris.app"
test "$(readlink "$mountpoint/Applications")" = /Applications
hdiutil detach -quiet "$mountpoint"
mounted=false
if "$release"; then
  codesign --force --timestamp --sign "$DEVELOPER_ID_APPLICATION" "$stage/$filename"
  codesign --verify --strict "$stage/$filename"
  if ! xcrun notarytool submit "$stage/$filename" --keychain-profile "$NOTARY_PROFILE" --wait --output-format plist > "$stage/submission.plist"; then
    cat "$stage/submission.plist" >&2
    exit 1
  fi
  status=$(/usr/libexec/PlistBuddy -c 'Print :status' "$stage/submission.plist")
  if [ "$status" != "Accepted" ]; then
    /usr/bin/plutil -p "$stage/submission.plist" >&2
    exit 1
  fi
  xcrun stapler staple "$stage/$filename"
  xcrun stapler validate "$stage/$filename"
  spctl --assess --type open --context context:primary-signature "$stage/$filename"
fi
hdiutil verify -quiet "$stage/$filename"
mv -f "$stage/$filename" "$out/$filename"
echo "$out/$filename"
