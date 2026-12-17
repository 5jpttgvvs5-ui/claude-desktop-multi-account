#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
VERSION="${VERSION:-0.1.0-dev}"
IDENTITY="${SIGN_IDENTITY:--}"
SDK="${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}"
BUILD="$ROOT/build"
APP="$BUILD/Claude Multi Account.app"
BIN="$APP/Contents/MacOS/ClaudeMultiAccount"

mkdir -p "$BUILD/local"
rm -rf -- "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

for ARCH in arm64 x86_64; do
  xcrun swiftc -sdk "$SDK" -O -target "$ARCH-apple-macos13.0" \
    -module-cache-path "$BUILD/local/modules-$ARCH" \
    -o "$BUILD/local/ClaudeMultiAccount-$ARCH" Sources/ClaudeAccounts/*.swift
done
xcrun lipo -create "$BUILD/local/ClaudeMultiAccount-arm64" "$BUILD/local/ClaudeMultiAccount-x86_64" \
  -output "$BIN"

"$BIN" --render-app-icon "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>app.claude.multimanager</string>
  <key>CFBundleName</key><string>Claude Multi Account</string>
  <key>CFBundleDisplayName</key><string>Claude Multi Account</string>
  <key>CFBundleExecutable</key><string>ClaudeMultiAccount</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>NSHumanReadableCopyright</key><string>Copyright 2026 Project Contributors. MIT License.</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleURLTypes</key><array>
    <dict><key>CFBundleURLName</key><string>Claude callback</string>
          <key>CFBundleURLSchemes</key><array><string>claude</string></array></dict>
    <dict><key>CFBundleURLName</key><string>Claude Multi Account launcher</string>
          <key>CFBundleURLSchemes</key><array><string>claudeaccounts</string></array></dict>
  </array>
</dict></plist>
PLIST

if [[ "$IDENTITY" == "-" ]]; then
  codesign --force --sign - "$APP"
else
  codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"
fi
codesign --verify --deep --strict "$APP"
echo "Built $APP ($VERSION)"
