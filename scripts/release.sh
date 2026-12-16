#!/bin/bash
# Builds build/release/MacTreeSize.zip, signed and notarized so that it opens on any Mac.
#
# Needs a paid Apple Developer account, and once on each Mac:
#   1. A "Developer ID Application" certificate (Xcode > Settings > Accounts > Manage Certificates).
#   2. A login for Apple's notary service, saved in the keychain as "MacTreeSize":
#        xcrun notarytool store-credentials MacTreeSize --apple-id <email> --team-id <team>
set -euo pipefail
cd "$(dirname "$0")/.."
identity="${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | grep -m1 -o 'Developer ID Application: [^"]*' || true)}"
if [[ -z "$identity" ]]; then
    echo "No Developer ID Application certificate found; see the top of this script." >&2
    exit 1
fi
out=build/release
mkdir -p "$out"
rm -f "$out/MacTreeSize.zip"
app="$out/MacTreeSize.app"
UNIVERSAL=1 APP="$app" SIGN_IDENTITY="$identity" SIGN_FLAGS="--options runtime --timestamp" scripts/build-app.sh
codesign --verify --strict "$app"

ditto -c -k --keepParent "$app" "$out/upload.zip"
xcrun notarytool submit "$out/upload.zip" --keychain-profile MacTreeSize --wait
rm "$out/upload.zip"
xcrun stapler staple "$app"  # Fails if Apple did not accept the app.
spctl --assess --type execute --verbose "$app"
ditto -c -k --keepParent "$app" "$out/MacTreeSize.zip"
echo "Ready: $PWD/$out/MacTreeSize.zip"
