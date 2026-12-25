#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
work=$(mktemp -d "${TMPDIR:-/tmp}/HopirisChecks.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
cp -R Resources/*.lproj Resources/MenuIcon.pdf "$work/"
xcrun swiftc -parse-as-library -swift-version 5 -target "$(uname -m)-apple-macos13" \
  -module-cache-path "$work/cache" Sources/{Localization,Monitor,Panel,TailnetAPI,TailnetViews,Traffic}.swift \
  "$PWD"/Tests/Checks.swift -o "$work/checks"
cd "$work"
./checks
./checks --socket
./checks --layout
for lang in en zh-Hans zh-Hant; do
  ./checks --layout --tail-state Running --derp -AppleLanguages "($lang)" --expect-language "$lang"
  ./checks --layout --tail-state missing --single -AppleLanguages "($lang)" --expect-language "$lang"
done
./checks --layout --tail-state Stopped --global
./checks --layout --tail-state NeedsLogin --direct
./checks --layout --tail-state Running --single
