#!/bin/bash
# Builds build/MacTreeSize.app.
#
# By default the app is signed for this Mac only, and macOS may ask for Full Disk Access again
# after every build. To keep the permission, sign with your own certificate:
#   SIGN_IDENTITY="Apple Development: …" scripts/build-app.sh
# (`security find-identity -v -p codesigning` lists what you have.)
set -euo pipefail
cd "$(dirname "$0")/.."
flags=(-c release --product MacTreeSize)
# UNIVERSAL=1 builds for both Apple silicon and Intel.
if [[ "${UNIVERSAL:-}" ]]; then flags+=(--arch arm64 --arch x86_64); fi
swift build "${flags[@]}"
app="${APP:-build/MacTreeSize.app}"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$(swift build "${flags[@]}" --show-bin-path)/MacTreeSize" "$app/Contents/MacOS/"
cp Resources/Info.plist "$app/Contents/"
cp -R Resources/AppIcon.icns Resources/*.lproj "$app/Contents/Resources/"
codesign --force --sign "${SIGN_IDENTITY:--}" ${SIGN_FLAGS:-} "$app"
echo "Built $PWD/$app"
