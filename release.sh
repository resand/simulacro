#!/bin/sh
# Builds an optimized Simulacro.app into dist/ and zips it for sharing. Usage: ./release.sh
# As is, it is signed for this Mac only (see run.sh) and macOS blocks it on another one. To share it, with a paid account:
#   IDENTITY=<hash of your "Developer ID Application"> NOTARY="--keychain-profile simulacro" ./release.sh
# The hash is in `security find-identity -v -p codesigning`: a name with an accent is not found, and with several teams
# it leaves no doubt. NOTARY is how `xcrun notarytool` signs in.
set -e
cd "$(dirname "$0")"
./check.sh
rm -rf dist
mkdir -p dist
CONFIG=release APP=dist/Simulacro.app NO_OPEN=1 ./run.sh
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Info.plist)
zip() { ditto -c -k --keepParent dist/Simulacro.app "dist/Simulacro-$VERSION.zip"; }
zip
if [ -n "$NOTARY" ]; then
    # shellcheck disable=SC2086 # several arguments on purpose
    xcrun notarytool submit "dist/Simulacro-$VERSION.zip" $NOTARY --wait
    xcrun stapler staple dist/Simulacro.app # fails if Apple rejected it: `xcrun notarytool log <id>` says why
    spctl --assess --type execute -v dist/Simulacro.app
    zip # again, now with Apple's ticket inside
fi
echo "dist/Simulacro-$VERSION.zip"
