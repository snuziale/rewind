#!/bin/bash
#
# Installs the latest Rewind release into /Applications.
#
#   curl -fsSL https://raw.githubusercontent.com/snuziale/rewind/main/scripts/install.sh | bash
#
# Options (after `bash -s --` when piping):
#   --no-open    do not launch Rewind after installing
# Environment:
#   REWIND_INSTALL_DIR   where to put Rewind.app (default /Applications)
#   REWIND_SKIP_ATTESTATION=1   install even if the build provenance check fails

set -euo pipefail

REPO="snuziale/rewind"
APP_NAME="Rewind"
INSTALL_DIR="${REWIND_INSTALL_DIR:-/Applications}"
OPEN_AFTER=1
[[ "${1:-}" == "--no-open" ]] && OPEN_AFTER=0

if [[ "$(uname)" != "Darwin" ]]; then
    echo "Rewind only runs on macOS." >&2
    exit 1
fi

# The "latest" page redirects to the newest release tag
LATEST_URL="$(curl -fsSLI -o /dev/null -w '%{url_effective}' "https://github.com/$REPO/releases/latest")"
TAG="${LATEST_URL##*/}"
if [[ "$TAG" != v* ]]; then
    echo "Could not find the latest release of $REPO." >&2
    exit 1
fi
VERSION="${TAG#v}"
DMG_NAME="$APP_NAME-$VERSION.dmg"
BASE_URL="https://github.com/$REPO/releases/download/$TAG"

WORK="$(mktemp -d)"
MOUNT="$WORK/mount"
cleanup() {
    hdiutil detach "$MOUNT" -quiet 2> /dev/null || true
    rm -rf "$WORK"
}
trap cleanup EXIT

echo "==> Downloading $APP_NAME $VERSION"
curl -fsSL -o "$WORK/$DMG_NAME" "$BASE_URL/$DMG_NAME"
curl -fsSL -o "$WORK/$DMG_NAME.sha256" "$BASE_URL/$DMG_NAME.sha256"

echo "==> Verifying checksum"
(cd "$WORK" && shasum -a 256 -c "$DMG_NAME.sha256" > /dev/null)

# The checksum comes from the same release as the disk image, so it only catches
# a damaged download. The build provenance attestation is signed by the release
# workflow itself: it proves the disk image was built by this repository's
# workflow and was not swapped afterwards. Checking it needs the GitHub CLI.
if [[ "${REWIND_SKIP_ATTESTATION:-}" == 1 ]]; then
    echo "    (provenance check skipped: REWIND_SKIP_ATTESTATION=1)"
elif command -v gh > /dev/null 2>&1 && gh auth status > /dev/null 2>&1; then
    echo "==> Verifying build provenance"
    if ! gh attestation verify "$WORK/$DMG_NAME" \
        --repo "$REPO" \
        --signer-workflow "$REPO/.github/workflows/release.yml" > /dev/null 2>&1; then
        echo "Provenance check failed: this disk image was not built by $REPO's release workflow." >&2
        echo "Nothing was installed. Set REWIND_SKIP_ATTESTATION=1 to install anyway." >&2
        exit 1
    fi
else
    echo "    (provenance not verified: needs the GitHub CLI, signed in: https://cli.github.com)"
fi

echo "==> Installing to $INSTALL_DIR"
mkdir -p "$MOUNT"
hdiutil attach "$WORK/$DMG_NAME" -nobrowse -readonly -mountpoint "$MOUNT" -quiet

DEST="$INSTALL_DIR/$APP_NAME.app"
# Copy next to the destination first, so a failed copy leaves any installed
# version untouched
rm -rf "$DEST.new"
ditto "$MOUNT/$APP_NAME.app" "$DEST.new"
if [[ -d "$DEST" ]]; then
    # Replacing an installed copy: quit it if it is running
    pkill -f "$DEST/Contents/MacOS/$APP_NAME" 2> /dev/null || true
    sleep 1
    rm -rf "$DEST"
fi
mv "$DEST.new" "$DEST"

echo "==> Installed $DEST"
if [[ "$OPEN_AFTER" == 1 ]]; then
    open "$DEST"
    echo "    Allow Rewind under System Settings › Privacy & Security › Screen Recording."
fi
