#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p build/modules
tmp=$(mktemp -d "$PWD/build/stage.XXXXXXXX")
target="$tmp/AIWatch.app"
mkdir -p "$target/Contents/MacOS" "$target/Contents/Resources" "$tmp/AIWatch.iconset"
cp Info.plist "$target/Contents/"
cp Resources/settings.json "$target/Contents/Resources/"
xcrun swift -module-cache-path "$PWD/build/modules" Tools/Icon.swift "$tmp/AIWatch.iconset"
iconutil -c icns "$tmp/AIWatch.iconset" -o "$target/Contents/Resources/AIWatch.icns"
for arch in arm64 x86_64; do
  xcrun swiftc -O -target "$arch-apple-macos13.0" -module-cache-path "$PWD/build/modules" \
    -file-prefix-map "$PWD"=. -debug-prefix-map "$PWD"=. Sources/*.swift -o "$tmp/$arch"
  strip -S "$tmp/$arch"
done
xcrun lipo -create "$tmp/arm64" "$tmp/x86_64" -output "$target/Contents/MacOS/AIWatch"
xattr -cr "$target"
codesign --force --sign - --timestamp=none "$target"
codesign --verify --strict "$target"
"$target/Contents/MacOS/AIWatch" --audit
if [[ -e build/AIWatch.app ]]; then mv build/AIWatch.app "$tmp/previous.app"; fi
mv "$target" build/
