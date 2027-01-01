#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
target=build/AIWatch.app
mkdir -p "$target/Contents/MacOS" "$target/Contents/Resources"
cp Info.plist "$target/Contents/"
cp Resources/{gate.py,retun.py,settings.json} "$target/Contents/Resources/"
xcrun swiftc -module-cache-path "$PWD/build/modules" Sources/AIWatch.swift -o "$target/Contents/MacOS/AIWatch"
codesign --force --sign - "$target"
codesign --verify --strict "$target"
"$target/Contents/MacOS/AIWatch" --audit
