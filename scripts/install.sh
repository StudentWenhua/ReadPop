#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
INSTALL_APP_DIR="$HOME/Applications"
INSTALL_BIN_DIR="$HOME/.local/bin"
LEGACY_APP_DIR="$HOME/.local/share/readpop"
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

# Stop any running older instance before replacing the app bundle.
if [[ -x "$INSTALL_BIN_DIR/readpop" ]]; then
    "$INSTALL_BIN_DIR/readpop" --stop >/dev/null 2>&1 || true
fi

mkdir -p "$INSTALL_APP_DIR" "$INSTALL_BIN_DIR"

echo "==> Building ReadPop.app in $INSTALL_APP_DIR..."
"$ROOT_DIR/scripts/build.sh" "$INSTALL_APP_DIR"

echo "==> Linking native CLI to $INSTALL_BIN_DIR/readpop..."
ln -sfn "$INSTALL_APP_DIR/ReadPop.app/Contents/MacOS/ReadPop" "$INSTALL_BIN_DIR/readpop"

# Migrate cleanly from legacy v0.2.x ~/.local/share/readpop and Automator .workflow files.
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [[ -d "$LEGACY_APP_DIR/ReadPop.app" ]]; then
    echo "==> Cleaning up legacy app bundle at $LEGACY_APP_DIR..."
    if [[ -x "$LSREGISTER" ]]; then
        "$LSREGISTER" -u "$LEGACY_APP_DIR/ReadPop.app" >/dev/null 2>&1 || true
    fi
    rm -rf "$LEGACY_APP_DIR"
fi
if [[ -d "$SERVICES_DIR/${SERVICE_NAME}.workflow" || -d "$SERVICES_DIR/${CLIPBOARD_SERVICE_NAME}.workflow" ]]; then
    echo "==> Migrating legacy Automator Quick Actions to native macOS Services..."
    rm -rf "$SERVICES_DIR/${SERVICE_NAME}.workflow"
    rm -rf "$SERVICES_DIR/${CLIPBOARD_SERVICE_NAME}.workflow"
fi

if [[ "$SKIP_SERVICE" -eq 0 ]]; then
    echo "==> Registering native macOS Services & document types..."
    if [[ -x "$LSREGISTER" ]]; then
        "$LSREGISTER" -f "$INSTALL_APP_DIR/ReadPop.app" >/dev/null 2>&1 || true
    fi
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
    echo "Tip: Open ReadPop anytime via Spotlight to browse your Library, or customize shortcuts in System Settings:"
    echo "  open \"x-apple.systempreferences:com.apple.Keyboard-Settings.extension\""
    echo "  -> Keyboard Shortcuts -> Services -> ${SERVICE_NAME} / ${CLIPBOARD_SERVICE_NAME}"
fi
