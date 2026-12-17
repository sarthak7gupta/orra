#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_VERSION="${APP_VERSION:-1.0.0}"
SIGNING_IDENTITY="${SIGNING_IDENTITY:--}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"

if [ -n "$NOTARY_PROFILE" ] && [ "$SIGNING_IDENTITY" = "-" ]; then
    echo "Error: NOTARY_PROFILE requires a valid Developer ID SIGNING_IDENTITY (cannot notarize ad-hoc builds)." >&2
    exit 1
fi

# 1. Build universal release Orra.app
SIGNING_IDENTITY="$SIGNING_IDENTITY" APP_VERSION="$APP_VERSION" \
    "$ROOT_DIR/scripts/build-app.sh" release

APP_DIR="$ROOT_DIR/dist/Orra.app"
STAGING_DIR="$(mktemp -d)"
trap 'rm -rf "$STAGING_DIR"' EXIT

cp -R "$APP_DIR" "$STAGING_DIR/Orra.app"
ln -s /Applications "$STAGING_DIR/Applications"

DMG_PATH="$ROOT_DIR/dist/Orra-${APP_VERSION}.dmg"
rm -f "$DMG_PATH"

hdiutil create \
    -volname "Orra" \
    -srcfolder "$STAGING_DIR" \
    -ov \
    -format UDZO \
    "$DMG_PATH"

if [ "$SIGNING_IDENTITY" != "-" ]; then
    codesign --force --sign "$SIGNING_IDENTITY" --timestamp "$DMG_PATH"
fi

if [ -n "$NOTARY_PROFILE" ]; then
    ditto -c -k --keepParent "$ROOT_DIR/dist/engines-$APP_VERSION" "$STAGING_DIR/engines.zip"
    xcrun notarytool submit "$STAGING_DIR/engines.zip" --keychain-profile "$NOTARY_PROFILE" --wait
    echo "Submitting $DMG_PATH for Apple notarization (profile: $NOTARY_PROFILE)..."
    xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$DMG_PATH"
fi

echo "Release DMG ready: $DMG_PATH"
