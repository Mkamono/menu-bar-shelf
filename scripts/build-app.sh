#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

app="dist/Menu Bar Shelf.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"

xcrun swiftc -warnings-as-errors -O -target arm64-apple-macos27.0 src/*.swift \
  -o "$app/Contents/MacOS/MenuBarShelf"
cp Info.plist "$app/Contents/"
cp Resources/AppIcon.icns "$app/Contents/Resources/"

if [[ -n "${VERSION:-}" ]]; then
  plutil -replace CFBundleShortVersionString -string "$VERSION" "$app/Contents/Info.plist"
fi

codesign --force --sign - "$app"
codesign --verify --strict "$app"
echo "Built $app"
