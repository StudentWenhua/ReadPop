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
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>0.3.3</string>
    <key>CFBundleVersion</key>
    <string>15</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Readable Document</string>
            <key>CFBundleTypeRole</key>
            <string>Viewer</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>org.idpf.epub-container</string>
                <string>com.apple.ibooks.epub</string>
                <string>net.daringfireball.markdown</string>
                <string>public.plain-text</string>
                <string>public.json</string>
                <string>public.yaml</string>
            </array>
        </dict>
    </array>
    <key>NSServices</key>
    <array>
        <dict>
            <key>NSMenuItem</key>
            <dict>
                <key>default</key>
                <string>ReadPop</string>
            </dict>
            <key>NSMessage</key>
            <string>handleReadSelection</string>
            <key>NSPortName</key>
            <string>ReadPop</string>
            <key>NSSendTypes</key>
            <array>
                <string>public.utf8-plain-text</string>
                <string>NSStringPboardType</string>
            </array>
            <key>NSSendFileTypes</key>
            <array>
                <string>org.idpf.epub-container</string>
                <string>com.apple.ibooks.epub</string>
                <string>net.daringfireball.markdown</string>
                <string>public.plain-text</string>
                <string>public.json</string>
                <string>public.yaml</string>
            </array>
        </dict>
        <dict>
            <key>NSMenuItem</key>
            <dict>
                <key>default</key>
                <string>ReadPop Clipboard</string>
            </dict>
            <key>NSMessage</key>
            <string>handleReadClipboard</string>
            <key>NSPortName</key>
            <string>ReadPop</string>
        </dict>
    </array>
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
    -framework UniformTypeIdentifiers \
    -lcompression \
    -lxml2 \
    -o "$MACOS_DIR/ReadPop" \
    "$ROOT_DIR/Sources/Localization.swift" \
    "$ROOT_DIR/Sources/Config.swift" \
    "$ROOT_DIR/Sources/TextSegmenter.swift" \
    "$ROOT_DIR/Sources/ZipArchive.swift" \
    "$ROOT_DIR/Sources/EPUBParser.swift" \
    "$ROOT_DIR/Sources/MarkdownParser.swift" \
    "$ROOT_DIR/Sources/PagedTextBook.swift" \
    "$ROOT_DIR/Sources/DocumentLoader.swift" \
    "$ROOT_DIR/Sources/LibraryStore.swift" \
    "$ROOT_DIR/Sources/TTSProviders.swift" \
    "$ROOT_DIR/Sources/TTSEngine.swift" \
    "$ROOT_DIR/Sources/ReadingSession.swift" \
    "$ROOT_DIR/Sources/ChapterWindowModel.swift" \
    "$ROOT_DIR/Sources/TOCPopover.swift" \
    "$ROOT_DIR/Sources/LibraryView.swift" \
    "$ROOT_DIR/Sources/ReaderWindow.swift" \
    "$ROOT_DIR/Sources/CLIDispatcher.swift" \
    "$ROOT_DIR/Sources/main.swift"

if [ -f "$ROOT_DIR/Resources/AppIcon.icns" ]; then
    cp "$ROOT_DIR/Resources/AppIcon.icns" "$RES_DIR/AppIcon.icns"
fi

chmod +x "$MACOS_DIR/ReadPop"
codesign --force --sign - "$APP_DIR" >/dev/null 2>&1 || true
echo "Built $APP_DIR"
