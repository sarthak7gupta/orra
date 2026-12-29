#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="$ROOT_DIR/dist/Orra.app"
BUILD_CONFIG="${1:-debug}"
SIGNING_IDENTITY="${SIGNING_IDENTITY:--}"
APP_VERSION="${APP_VERSION:-1.1.0}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
UNIVERSAL="${UNIVERSAL:-}"

cd "$ROOT_DIR"

# SwiftPM 6.4 stamps the deployment target as the SDK version, and macOS then turns off
# Liquid Glass for the app. Passing the SDK to the linker records the real version.
SDK="$(xcrun --sdk macosx --show-sdk-path)"
SDK_FLAGS=(-Xswiftc -Xclang-linker -Xswiftc -isysroot -Xswiftc -Xclang-linker -Xswiftc "$SDK")

if [ "$BUILD_CONFIG" = "release" ] && [ "${UNIVERSAL:-1}" = "1" ]; then
    ARCHS="arm64 x86_64" "$ROOT_DIR/scripts/build-engines.sh"
    swift build -c release --arch arm64 --arch x86_64 "${SDK_FLAGS[@]}"
    BIN_DIR="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"
    BIN_PATH="$BIN_DIR/OrraMac"
else
    "$ROOT_DIR/scripts/build-engines.sh"
    swift build -c "$BUILD_CONFIG" "${SDK_FLAGS[@]}"
    BIN_DIR="$(swift build -c "$BUILD_CONFIG" --show-bin-path)"
    BIN_PATH="$BIN_DIR/OrraMac"
fi

if vtool -show-build "$BIN_PATH" | awk '$1 == "sdk" && $2 < 26 { old = 1 } END { exit !old }'; then
    echo "Error: $BIN_PATH was linked as a pre-macOS 26 app, so Liquid Glass would be off." >&2
    exit 1
fi

rm -rf "$APP_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

# Ship only the pins. Publish these standalone binaries with the matching DMG.
[[ "$APP_VERSION" =~ ^[0-9A-Za-z._-]+$ ]] || exit 1
assets="$ROOT_DIR/dist/engines-$APP_VERSION"
mkdir -p "$assets"
manifest="$APP_DIR/Contents/Resources/Engines.plist"
plutil -create xml1 "$manifest"
plutil -insert version -string "$APP_VERSION" "$manifest"
if [ "$SIGNING_IDENTITY" = "-" ] || [ "${LOCAL_ENGINES:-0}" = "1" ]; then
    plutil -insert local -bool YES "$manifest"
fi
plutil -insert files -dictionary "$manifest"
cp .build/engines/bin/*-LICENSE* "$APP_DIR/Contents/Resources/"
for engine in llama-completion llama-server whisper-cli sherpa-onnx-offline tinyasr-cli; do
    helper="$assets/$engine"
    cp ".build/engines/bin/$engine" "$helper"
    if [ "$SIGNING_IDENTITY" = "-" ]; then
        codesign --force --sign - "$helper"
    else
        codesign --force --options runtime --timestamp --sign "$SIGNING_IDENTITY" "$helper"
    fi
    plutil -insert "files.$engine" -dictionary "$manifest"
    plutil -insert "files.$engine.sha256" -string "$(shasum -a 256 "$helper" | cut -d' ' -f1)" "$manifest"
    plutil -insert "files.$engine.size" -integer "$(stat -f %z "$helper")" "$manifest"
done
echo "Engine assets for GitHub release v$APP_VERSION: $assets"
cp "$BIN_PATH" "$APP_DIR/Contents/MacOS/Orra"
if [ -f "$ROOT_DIR/Packaging/AppIcon.icns" ]; then
    cp "$ROOT_DIR/Packaging/AppIcon.icns" "$APP_DIR/Contents/Resources/AppIcon.icns"
fi

cat > "$APP_DIR/Contents/Info.plist" << EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>Orra</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>app.orra.mac</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Orra</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${APP_VERSION}</string>
    <key>CFBundleVersion</key>
    <string>${BUILD_NUMBER}</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSMicrophoneUsageDescription</key>
    <string>Orra needs microphone access to transcribe your speech.</string>
    <key>NSSpeechRecognitionUsageDescription</key>
    <string>Orra uses on-device Apple Speech Recognition for offline dictation.</string>
</dict>
</plist>
EOF

if [ "$SIGNING_IDENTITY" = "-" ]; then
    codesign --force --sign - "$APP_DIR"
else
    codesign --force --options runtime \
        --entitlements "$ROOT_DIR/Packaging/entitlements.mac.plist" \
        --sign "$SIGNING_IDENTITY" \
        --timestamp "$APP_DIR"
fi

echo "Built $APP_DIR (version $APP_VERSION, sign=$SIGNING_IDENTITY, archs=$(lipo -archs "$APP_DIR/Contents/MacOS/Orra"))"
