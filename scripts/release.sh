#!/bin/sh
# Builds the zip for a GitHub release: Release build, debug symbols stripped, signed with the "Isola Release"
# certificate (scripts/make-release-cert.sh). A build signed with your Apple Development certificate carries the
# certificate's email address, and debug symbols carry your Mac's user folder; neither should go out in a download.
# Every release must use the same certificate: macOS keeps users' permissions only while it stays the same.
# Usage: scripts/release.sh [outdir]
set -e
cd "$(dirname "$0")/.."
OUT="${1:-$HOME/Desktop}"
SIGN="${ISOLA_SIGN_ID:-Isola Release}"
security find-certificate -c "$SIGN" >/dev/null 2>&1 || {
    echo "No \"$SIGN\" certificate in your keychain. Import your backup, or run scripts/make-release-cert.sh once." >&2
    exit 1
}
DD="$HOME/Library/Developer/Xcode/DerivedData/IsolaRelease.noindex"
xcodegen generate >/dev/null
xcodebuild -project Isola.xcodeproj -scheme Isola -configuration Release -derivedDataPath "$DD" build </dev/null | grep -E "error:|BUILD (SUCCEEDED|FAILED)"
VERSION=$(defaults read "$DD/Build/Products/Release/Isola.app/Contents/Info.plist" CFBundleShortVersionString)
WORK=$(mktemp -d)
ditto "$DD/Build/Products/Release/Isola.app" "$WORK/Isola.app"
C="$WORK/Isola.app/Contents"
strip -S -x "$C/MacOS/Isola" "$C/Resources/libIsolaMediaRemote.dylib"
# Remove the build's own signatures first: re-signing over them can leave the old certificate's bytes (with its
# email address) behind in the binary.
codesign --remove-signature "$C/Resources/libIsolaMediaRemote.dylib"
codesign --remove-signature "$C/MacOS/Isola"
codesign --force --sign "$SIGN" "$C/Resources/libIsolaMediaRemote.dylib"
codesign --force --sign "$SIGN" --entitlements Isola/Isola.entitlements "$WORK/Isola.app"
codesign --verify --deep --strict "$WORK/Isola.app"
# A debuggable build would let other programs attach to Isola and borrow its permissions.
if codesign -d --entitlements - "$WORK/Isola.app" 2>/dev/null | grep -q get-task-allow; then
    echo "The build is debuggable (get-task-allow); not packaging." >&2
    exit 1
fi
[ -f "$C/Resources/LICENSE" ] || { echo "LICENSE missing from the app; not packaging." >&2; exit 1; }
# Stop if anything personal is left: the user folder, or an email address in a signature.
if grep -rlaE "/Users/|@[A-Za-z0-9.-]+\.(com|net|org|cz)" "$WORK/Isola.app" | grep -v "\.car$"; then
    echo "Personal details found in the files above; not packaging." >&2
    rm -rf "$WORK"
    exit 1
fi
ditto -c -k --sequesterRsrc --keepParent "$WORK/Isola.app" "$OUT/Isola-$VERSION.zip"
rm -rf "$WORK"
echo "$OUT/Isola-$VERSION.zip"
