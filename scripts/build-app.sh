#!/bin/bash
# Builds build/MacTreeSize.app.
#
# By default the app is signed for this Mac only, and macOS may ask for Full Disk Access again
# after every build. To keep the permission, sign with your own certificate:
#   SIGN_IDENTITY="Apple Development: …" scripts/build-app.sh
# (`security find-identity -v -p codesigning` lists what you have.)
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release --product MacTreeSize
app=build/MacTreeSize.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$(swift build -c release --show-bin-path)/MacTreeSize" "$app/Contents/MacOS/"
cp Resources/Info.plist "$app/Contents/"
cp -R Resources/AppIcon.icns Resources/*.lproj "$app/Contents/Resources/"
codesign --force --sign "${SIGN_IDENTITY:--}" "$app"
echo "Built $PWD/$app"
