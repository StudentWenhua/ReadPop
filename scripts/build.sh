#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DIR="${1:-$ROOT_DIR/build}"
APP_DIR="$OUT_DIR/ReadPop.app"
MACOS_DIR="$APP_DIR/Contents/MacOS"
RES_DIR="$APP_DIR/Contents/Resources"

mkdir -p "$MACOS_DIR" "$RES_DIR"

cat > "$APP_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>ReadPop</string>
    <key>CFBundleIdentifier</key>
    <string>io.readpop.macos</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>ReadPop</string>
    <key>CFBundleDisplayName</key>
    <string>ReadPop</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.2.8</string>
    <key>CFBundleVersion</key>
    <string>10</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

/usr/bin/swiftc \
    -O \
    -target "$(uname -m)-apple-macosx14.0" \
    -swift-version 6 \
    -warnings-as-errors \
    -framework AppKit \
    -framework AVFoundation \
    -o "$MACOS_DIR/ReadPop" \
    "$ROOT_DIR/Sources/Localization.swift" \
    "$ROOT_DIR/Sources/Config.swift" \
    "$ROOT_DIR/Sources/TextSegmenter.swift" \
    "$ROOT_DIR/Sources/TTSProviders.swift" \
    "$ROOT_DIR/Sources/TTSEngine.swift" \
    "$ROOT_DIR/Sources/ReaderWindow.swift" \
    "$ROOT_DIR/Sources/CLIDispatcher.swift" \
    "$ROOT_DIR/Sources/main.swift"

chmod +x "$MACOS_DIR/ReadPop"
echo "Built $APP_DIR"
