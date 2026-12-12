#!/bin/bash
# Builds build/<APP_NAME>.app. No Xcode project needed, just the command line tools.
#
#   ./build.sh                                   ad-hoc signed, for this Mac only
#   SIGN_IDENTITY="Developer ID Application: …" ./build.sh    signed for distribution
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="${APP_NAME:-BringBackGlow}"
BUNDLE_ID="${BUNDLE_ID:-org.otamaps.bringbackglow}"
VERSION="${VERSION:-0.1.0}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"

APP="build/$APP_NAME.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O -swift-version 5 -parse-as-library \
    -target arm64-apple-macos14.2 \
    Sources/*.swift \
    -o "$APP/Contents/MacOS/$APP_NAME"

if [ -f Resources/AppIcon.icns ]; then
    cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
fi

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>$APP_NAME</string>
    <key>CFBundleDisplayName</key><string>$APP_NAME</string>
    <key>CFBundleExecutable</key><string>$APP_NAME</string>
    <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>14.2</string>
    <key>LSUIElement</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSAudioCaptureUsageDescription</key><string>$APP_NAME listens to what your Mac is playing so the lid logo can pulse with the music. Nothing is recorded or stored.</string>
</dict>
</plist>
EOF

if [ "$SIGN_IDENTITY" = "-" ]; then
    codesign --force --sign - "$APP"
else
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$APP"
fi

codesign --verify --strict "$APP"
echo "Built $APP ($(codesign -dv "$APP" 2>&1 | grep -E '^(Authority|Signature)' | head -1))"
