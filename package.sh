#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
version=$(plutil -extract CFBundleShortVersionString raw Info.plist)
asset="AIWatch-$version-universal.dmg"
stage=$(mktemp -d "$PWD/build/disk.XXXXXXXX")
mkdir "$stage/contents"
ditto --noextattr --noqtn --norsrc build/AIWatch.app "$stage/contents/AIWatch.app"
codesign --verify --strict "$stage/contents/AIWatch.app"
ln -s /Applications "$stage/contents/Applications"
if diskutil image create from --help >/dev/null 2>&1; then
  diskutil image create from --format UDZO --volumeName "AIWatch $version" "$stage/contents" "$stage/$asset"
else
  hdiutil create -fs HFS+ -volname "AIWatch $version" -srcfolder "$stage/contents" -format UDZO -srcowners off -noanyowners -nospotlight "$stage/$asset"
fi
mv "$stage/$asset" build/
cd build
shasum -a 256 "$asset" > "$asset.sha256"
