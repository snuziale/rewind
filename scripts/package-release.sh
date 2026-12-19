#!/bin/bash
#
# Builds a universal Release build of Rewind and packages it as a drag-to-install
# disk image: build/release/Rewind-<version>.dmg (plus a .sha256 file).
#
# Usage: scripts/package-release.sh <version>      e.g. 1.2.0 or v1.2.0
#
# Optional environment:
#   BUILD_NUMBER       CFBundleVersion (default 1)
#   SIGNING_IDENTITY   e.g. "Developer ID Application: Name (TEAMID)". Without it
#                      the app is ad-hoc signed and Gatekeeper will warn on first
#                      launch.
#   NOTARY_APPLE_ID, NOTARY_PASSWORD, NOTARY_TEAM_ID
#                      Apple ID, app-specific password and team ID. When all three
#                      are set (and SIGNING_IDENTITY is), the disk image is
#                      notarized and stapled.

set -euo pipefail

if [[ $# -lt 1 ]]; then
    echo "usage: $0 <version>" >&2
    exit 1
fi

VERSION="${1#v}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
SIGNING_IDENTITY="${SIGNING_IDENTITY:-}"

APP_NAME="Rewind"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DERIVED_DATA="$ROOT/build/ReleaseDerivedData"
OUT_DIR="$ROOT/build/release"
STAGING="$OUT_DIR/dmg"
APP="$DERIVED_DATA/Build/Products/Release/$APP_NAME.app"
DMG="$OUT_DIR/$APP_NAME-$VERSION.dmg"

cd "$ROOT"
rm -rf "$OUT_DIR"
mkdir -p "$STAGING"

# --- Build ------------------------------------------------------------------

SIGN_FLAGS=(CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=)
if [[ -n "$SIGNING_IDENTITY" ]]; then
    # Notarization needs the hardened runtime and a secure timestamp
    SIGN_FLAGS+=(
        "CODE_SIGN_IDENTITY=$SIGNING_IDENTITY"
        ENABLE_HARDENED_RUNTIME=YES
        CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO
        "OTHER_CODE_SIGN_FLAGS=--timestamp"
    )
else
    SIGN_FLAGS+=(CODE_SIGN_IDENTITY=-)
fi

echo "==> Building $APP_NAME $VERSION ($BUILD_NUMBER)"
xcodebuild \
    -project "$APP_NAME.xcodeproj" \
    -scheme "$APP_NAME" \
    -configuration Release \
    -derivedDataPath "$DERIVED_DATA" \
    -destination 'generic/platform=macOS' \
    ARCHS="arm64 x86_64" \
    ONLY_ACTIVE_ARCH=NO \
    MARKETING_VERSION="$VERSION" \
    CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
    "${SIGN_FLAGS[@]}" \
    build > "$ROOT/build/release-build.log" 2>&1 || {
        tail -40 "$ROOT/build/release-build.log" >&2
        exit 1
    }

echo "==> Verifying"
codesign --verify --deep --strict "$APP"
echo "    architectures: $(lipo -archs "$APP/Contents/MacOS/$APP_NAME")"
echo "    version:       $(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"

# --- Disk image ---------------------------------------------------------------

echo "==> Creating disk image"
ditto "$APP" "$STAGING/$APP_NAME.app"
ln -s /Applications "$STAGING/Applications"
hdiutil create -volname "$APP_NAME" -srcfolder "$STAGING" -fs HFS+ -format UDZO -ov "$DMG" > /dev/null
rm -rf "$STAGING"

if [[ -n "$SIGNING_IDENTITY" ]]; then
    codesign --sign "$SIGNING_IDENTITY" --timestamp "$DMG"

    if [[ -n "${NOTARY_APPLE_ID:-}" && -n "${NOTARY_PASSWORD:-}" && -n "${NOTARY_TEAM_ID:-}" ]]; then
        echo "==> Notarizing"
        xcrun notarytool submit "$DMG" \
            --apple-id "$NOTARY_APPLE_ID" \
            --password "$NOTARY_PASSWORD" \
            --team-id "$NOTARY_TEAM_ID" \
            --wait
        xcrun stapler staple "$DMG"
    else
        echo "    (signed but not notarized: NOTARY_* not set)"
    fi
else
    echo "    (ad-hoc signed: SIGNING_IDENTITY not set)"
fi

(cd "$OUT_DIR" && shasum -a 256 "$(basename "$DMG")" > "$(basename "$DMG").sha256")

echo "==> Done"
echo "    $DMG"
