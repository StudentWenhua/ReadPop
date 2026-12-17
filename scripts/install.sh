#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
INSTALL_APP_DIR="$HOME/.local/share/readpop"
INSTALL_BIN_DIR="$HOME/.local/bin"
SERVICES_DIR="$HOME/Library/Services"
SERVICE_NAME="ReadPop"
CLIPBOARD_SERVICE_NAME="ReadPop Clipboard"
SHORTCUT="control+s"
CLIPBOARD_SHORTCUT="control+shift+s"
SKIP_SERVICE=0
SKIP_SHORTCUT=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --shortcut)
            if [[ $# -lt 2 || -z "${2:-}" ]]; then
                echo "Error: --shortcut requires a non-empty value (e.g. \"control+s\" or \"^s\")" >&2
                exit 1
            fi
            SHORTCUT="$2"
            shift 2
            ;;
        --clipboard-shortcut)
            if [[ $# -lt 2 || -z "${2:-}" ]]; then
                echo "Error: --clipboard-shortcut requires a non-empty value (e.g. \"control+shift+s\")" >&2
                exit 1
            fi
            CLIPBOARD_SHORTCUT="$2"
            shift 2
            ;;
        --no-shortcut)
            SKIP_SHORTCUT=1
            shift
            ;;
        --skip-service)
            SKIP_SERVICE=1
            shift
            ;;
        -h|--help)
            echo "Usage: ./scripts/install.sh [--shortcut KEY] [--clipboard-shortcut KEY] [--no-shortcut] [--skip-service]"
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            exit 1
            ;;
    esac
done

if ! command -v swiftc >/dev/null 2>&1; then
    echo "Error: swiftc not found. Install Xcode Command Line Tools first:" >&2
    echo "  xcode-select --install" >&2
    exit 1
fi

mkdir -p "$INSTALL_APP_DIR" "$INSTALL_BIN_DIR"

echo "==> Building ReadPop.app..."
"$ROOT_DIR/scripts/build.sh" "$INSTALL_APP_DIR"

echo "==> Linking native CLI to $INSTALL_BIN_DIR/readpop..."
ln -sfn "$INSTALL_APP_DIR/ReadPop.app/Contents/MacOS/ReadPop" "$INSTALL_BIN_DIR/readpop"

if [[ "$SKIP_SERVICE" -eq 0 ]]; then
    # 1. Selection Quick Action Service (Services -> Text -> ReadPop)
    WORKFLOW_DIR="$SERVICES_DIR/${SERVICE_NAME}.workflow"
    echo "==> Installing macOS Quick Action Service: $WORKFLOW_DIR"
    mkdir -p "$WORKFLOW_DIR/Contents"

    cat > "$WORKFLOW_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>NSServices</key>
    <array>
        <dict>
            <key>NSMenuItem</key>
            <dict>
                <key>default</key>
                <string>ReadPop</string>
            </dict>
            <key>NSMessage</key>
            <string>runWorkflowAsService</string>
            <key>NSRequiredContext</key>
            <dict/>
            <key>NSSendTypes</key>
            <array>
                <string>public.utf8-plain-text</string>
                <string>NSStringPboardType</string>
            </array>
        </dict>
    </array>
</dict>
</plist>
PLIST

    cat > "$WORKFLOW_DIR/Contents/document.wflow" <<'WFLOW'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>AMApplicationBuild</key>
    <string>523</string>
    <key>AMApplicationVersion</key>
    <string>2.10</string>
    <key>AMDocumentVersion</key>
    <string>2</string>
    <key>actions</key>
    <array>
        <dict>
            <key>action</key>
            <dict>
                <key>AMAccepts</key>
                <dict>
                    <key>Container</key>
                    <string>List</string>
                    <key>Optional</key>
                    <true/>
                    <key>Types</key>
                    <array>
                        <string>com.apple.cocoa.string</string>
                    </array>
                </dict>
                <key>AMActionVersion</key>
                <string>2.0.3</string>
                <key>AMApplication</key>
                <array>
                    <string>Automator</string>
                </array>
                <key>AMParameterProperties</key>
                <dict>
                    <key>COMMAND_STRING</key>
                    <dict/>
                    <key>CheckedForUserDefaultShell</key>
                    <dict/>
                    <key>inputMethod</key>
                    <dict/>
                    <key>shell</key>
                    <dict/>
                    <key>source</key>
                    <dict/>
                </dict>
                <key>AMProvides</key>
                <dict>
                    <key>Container</key>
                    <string>List</string>
                    <key>Types</key>
                    <array>
                        <string>com.apple.cocoa.string</string>
                    </array>
                </dict>
                <key>ActionBundlePath</key>
                <string>/System/Library/Automator/Run Shell Script.action</string>
                <key>ActionName</key>
                <string>Run Shell Script</string>
                <key>ActionParameters</key>
                <dict>
                    <key>COMMAND_STRING</key>
                    <string>export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
exec "$HOME/.local/bin/readpop" --bg</string>
                    <key>CheckedForUserDefaultShell</key>
                    <true/>
                    <key>inputMethod</key>
                    <integer>0</integer>
                    <key>shell</key>
                    <string>/bin/zsh</string>
                    <key>source</key>
                    <string></string>
                </dict>
                <key>BundleIdentifier</key>
                <string>com.apple.RunShellScript</string>
                <key>CFBundleVersion</key>
                <string>2.0.3</string>
                <key>CanShowSelectedItemsWhenRun</key>
                <false/>
                <key>CanShowWhenRun</key>
                <true/>
                <key>Category</key>
                <array>
                    <string>AMCategoryUtilities</string>
                </array>
                <key>Class Name</key>
                <string>RunShellScriptAction</string>
                <key>InputUUID</key>
                <string>4B7A8A6E-6C13-4E21-9A01-000000000001</string>
                <key>Keywords</key>
                <array>
                    <string>Shell</string>
                    <string>Script</string>
                </array>
                <key>OutputUUID</key>
                <string>4B7A8A6E-6C13-4E21-9A01-000000000002</string>
                <key>UUID</key>
                <string>4B7A8A6E-6C13-4E21-9A01-000000000003</string>
                <key>UnlocalizedApplications</key>
                <array>
                    <string>Automator</string>
                </array>
            </dict>
        </dict>
    </array>
    <key>connectors</key>
    <dict/>
    <key>workflowMetaData</key>
    <dict>
        <key>applicationBundleIDsByPath</key>
        <dict/>
        <key>applicationPaths</key>
        <array/>
        <key>inputTypeIdentifier</key>
        <string>com.apple.Automator.text</string>
        <key>outputTypeIdentifier</key>
        <string>com.apple.Automator.nothing</string>
        <key>presentationMode</key>
        <integer>11</integer>
        <key>processesInput</key>
        <integer>0</integer>
        <key>serviceInputTypeIdentifier</key>
        <string>com.apple.Automator.text</string>
        <key>serviceOutputTypeIdentifier</key>
        <string>com.apple.Automator.nothing</string>
        <key>serviceProcessesInput</key>
        <integer>0</integer>
        <key>systemImageName</key>
        <string>NSActionTemplate</string>
        <key>useAutomaticInputType</key>
        <integer>0</integer>
        <key>workflowTypeIdentifier</key>
        <string>com.apple.Automator.servicesMenu</string>
    </dict>
</dict>
</plist>
WFLOW

    # 2. Clipboard Quick Action Service (Services -> General -> ReadPop Clipboard)
    CLIP_WORKFLOW_DIR="$SERVICES_DIR/${CLIPBOARD_SERVICE_NAME}.workflow"
    echo "==> Installing macOS Quick Action Service: $CLIP_WORKFLOW_DIR"
    mkdir -p "$CLIP_WORKFLOW_DIR/Contents"

    cat > "$CLIP_WORKFLOW_DIR/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>NSServices</key>
    <array>
        <dict>
            <key>NSMenuItem</key>
            <dict>
                <key>default</key>
                <string>ReadPop Clipboard</string>
            </dict>
            <key>NSMessage</key>
            <string>runWorkflowAsService</string>
            <key>NSRequiredContext</key>
            <dict/>
        </dict>
    </array>
</dict>
</plist>
PLIST

    cat > "$CLIP_WORKFLOW_DIR/Contents/document.wflow" <<'WFLOW'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>AMApplicationBuild</key>
    <string>523</string>
    <key>AMApplicationVersion</key>
    <string>2.10</string>
    <key>AMDocumentVersion</key>
    <string>2</string>
    <key>actions</key>
    <array>
        <dict>
            <key>action</key>
            <dict>
                <key>AMAccepts</key>
                <dict>
                    <key>Container</key>
                    <string>List</string>
                    <key>Optional</key>
                    <true/>
                    <key>Types</key>
                    <array>
                        <string>com.apple.cocoa.string</string>
                    </array>
                </dict>
                <key>AMActionVersion</key>
                <string>2.0.3</string>
                <key>AMApplication</key>
                <array>
                    <string>Automator</string>
                </array>
                <key>AMParameterProperties</key>
                <dict>
                    <key>COMMAND_STRING</key>
                    <dict/>
                    <key>CheckedForUserDefaultShell</key>
                    <dict/>
                    <key>inputMethod</key>
                    <dict/>
                    <key>shell</key>
                    <dict/>
                    <key>source</key>
                    <dict/>
                </dict>
                <key>AMProvides</key>
                <dict>
                    <key>Container</key>
                    <string>List</string>
                    <key>Types</key>
                    <array>
                        <string>com.apple.cocoa.string</string>
                    </array>
                </dict>
                <key>ActionBundlePath</key>
                <string>/System/Library/Automator/Run Shell Script.action</string>
                <key>ActionName</key>
                <string>Run Shell Script</string>
                <key>ActionParameters</key>
                <dict>
                    <key>COMMAND_STRING</key>
                    <string>export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
exec "$HOME/.local/bin/readpop" --clipboard --bg</string>
                    <key>CheckedForUserDefaultShell</key>
                    <true/>
                    <key>inputMethod</key>
                    <integer>0</integer>
                    <key>shell</key>
                    <string>/bin/zsh</string>
                    <key>source</key>
                    <string></string>
                </dict>
                <key>BundleIdentifier</key>
                <string>com.apple.RunShellScript</string>
                <key>CFBundleVersion</key>
                <string>2.0.3</string>
                <key>CanShowSelectedItemsWhenRun</key>
                <false/>
                <key>CanShowWhenRun</key>
                <true/>
                <key>Category</key>
                <array>
                    <string>AMCategoryUtilities</string>
                </array>
                <key>Class Name</key>
                <string>RunShellScriptAction</string>
                <key>InputUUID</key>
                <string>4B7A8A6E-6C13-4E21-9A02-000000000001</string>
                <key>Keywords</key>
                <array>
                    <string>Shell</string>
                    <string>Script</string>
                </array>
                <key>OutputUUID</key>
                <string>4B7A8A6E-6C13-4E21-9A02-000000000002</string>
                <key>UUID</key>
                <string>4B7A8A6E-6C13-4E21-9A02-000000000003</string>
                <key>UnlocalizedApplications</key>
                <array>
                    <string>Automator</string>
                </array>
            </dict>
        </dict>
    </array>
    <key>connectors</key>
    <dict/>
    <key>workflowMetaData</key>
    <dict>
        <key>applicationBundleIDsByPath</key>
        <dict/>
        <key>applicationPaths</key>
        <array/>
        <key>inputTypeIdentifier</key>
        <string>com.apple.Automator.nothing</string>
        <key>outputTypeIdentifier</key>
        <string>com.apple.Automator.nothing</string>
        <key>presentationMode</key>
        <integer>11</integer>
        <key>processesInput</key>
        <integer>0</integer>
        <key>serviceInputTypeIdentifier</key>
        <string>com.apple.Automator.nothing</string>
        <key>serviceOutputTypeIdentifier</key>
        <string>com.apple.Automator.nothing</string>
        <key>serviceProcessesInput</key>
        <integer>0</integer>
        <key>systemImageName</key>
        <string>NSActionTemplate</string>
        <key>useAutomaticInputType</key>
        <integer>0</integer>
        <key>workflowTypeIdentifier</key>
        <string>com.apple.Automator.servicesMenu</string>
    </dict>
</dict>
</plist>
WFLOW

    /System/Library/CoreServices/pbs -flush >/dev/null 2>&1 || true
    /System/Library/CoreServices/pbs -update >/dev/null 2>&1 || true

    if [[ "$SKIP_SHORTCUT" -eq 0 ]]; then
        echo "==> Binding global shortcut ($SHORTCUT) for '${SERVICE_NAME}'..."
        "$INSTALL_BIN_DIR/readpop" --bind-shortcut "$SHORTCUT"
        echo "==> Binding global shortcut ($CLIPBOARD_SHORTCUT) for '${CLIPBOARD_SERVICE_NAME}'..."
        "$INSTALL_BIN_DIR/readpop" --bind-shortcut "$CLIPBOARD_SHORTCUT" --clipboard
    fi
fi

echo ""
echo "ReadPop installed successfully!"
"$INSTALL_BIN_DIR/readpop" --doctor || true

case ":$PATH:" in
    *":$INSTALL_BIN_DIR:"*) ;;
    *)
        echo ""
        echo "Note: $INSTALL_BIN_DIR is not in your PATH."
        echo "  Add this to ~/.zshrc to run 'readpop' from any terminal:"
        echo "  export PATH=\"\$HOME/.local/bin:\$PATH\""
        ;;
esac

if [[ "$SKIP_SERVICE" -eq 0 ]]; then
    echo ""
    echo "Tip: To customize your shortcuts anytime in System Settings:"
    echo "  open \"x-apple.systempreferences:com.apple.Keyboard-Settings.extension\""
    echo "  -> Keyboard Shortcuts -> Services -> Text -> ${SERVICE_NAME}"
    echo "  -> Keyboard Shortcuts -> Services -> General -> ${CLIPBOARD_SERVICE_NAME}"
fi
