#!/bin/bash
# Builds build/iMusic-<version>.dmg. With --appcast it also writes build/appcast.xml, the
# signed update list that installed copies of iMusic read. Nothing is uploaded.
#
# The update signing key lives in the login keychain (account "iMusic"), never in this folder.
# For a new version, first raise MARKETING_VERSION and CURRENT_PROJECT_VERSION in the project.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
derived="${DERIVED_DATA:-$work/derived}"

xcodebuild -quiet -project iMusic.xcodeproj -scheme iMusic -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "$derived" \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO build

app="$derived/Build/Products/Release/iMusic.app"
codesign --verify --deep --strict "$app"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")

mkdir -p build "$work/dmg"
ditto "$app" "$work/dmg/iMusic.app"
ln -s /Applications "$work/dmg/Applications"
# How the window looks in Finder: its size, big icons and the arrow behind them.
# window.DS_Store looks for this name. Version 1.0 used another one, so an old disk that is still
# open cannot lend its picture to this window.
cp scripts/dmg/background.tiff "$work/dmg/.guide-text.tiff"
cp scripts/dmg/window.DS_Store "$work/dmg/.DS_Store"
# The Terminal line in the picture cannot be copied, so it is also in this text file.
cp "scripts/dmg/Open iMusic.txt" "$work/dmg/"
hdiutil create -quiet -ov -volname iMusic -srcfolder "$work/dmg" -format UDZO "build/iMusic-$version.dmg"
echo "Made build/iMusic-$version.dmg"

if [ "${1:-}" = "--appcast" ]; then
  tools=$(find "$derived/SourcePackages/artifacts" -type d -path '*Sparkle/bin' | head -1)
  mkdir "$work/feed"
  cp "build/iMusic-$version.dmg" "$work/feed/"
  # macOS asks for permission to use the signing key.
  "$tools/generate_appcast" --account iMusic \
    --download-url-prefix "https://github.com/Wissem-Sahli-Engineer/iMusic/releases/download/v$version/" "$work/feed"
  cp "$work/feed/appcast.xml" build/
  echo "Made build/appcast.xml. Attach both files to the GitHub release named v$version."
fi
