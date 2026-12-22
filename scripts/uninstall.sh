#!/usr/bin/env bash
set -euo pipefail

PURGE_CONFIG=0
PURGE_LIBRARY=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --purge-config)
            PURGE_CONFIG=1
            shift
            ;;
        --purge-library)
            PURGE_LIBRARY=1
            shift
            ;;
        -h|--help)
            echo "Usage: ./scripts/uninstall.sh [--purge-config] [--purge-library]"
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            exit 1
            ;;
    esac
done

APP_BUNDLE="$HOME/Applications/ReadPop.app"
LEGACY_APP_BIN="$HOME/.local/share/readpop/ReadPop.app/Contents/MacOS/ReadPop"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

if [[ -x "$HOME/.local/bin/readpop" ]]; then
    "$HOME/.local/bin/readpop" --stop || true
    "$HOME/.local/bin/readpop" --unbind-shortcut || true
    "$HOME/.local/bin/readpop" --unbind-shortcut --clipboard || true
elif [[ -x "$APP_BUNDLE/Contents/MacOS/ReadPop" ]]; then
    "$APP_BUNDLE/Contents/MacOS/ReadPop" --stop || true
    "$APP_BUNDLE/Contents/MacOS/ReadPop" --unbind-shortcut || true
    "$APP_BUNDLE/Contents/MacOS/ReadPop" --unbind-shortcut --clipboard || true
elif [[ -x "$LEGACY_APP_BIN" ]]; then
    "$LEGACY_APP_BIN" --stop || true
    "$LEGACY_APP_BIN" --unbind-shortcut || true
    "$LEGACY_APP_BIN" --unbind-shortcut --clipboard || true
fi

if [[ -d "$APP_BUNDLE" ]]; then
    if [[ -x "$LSREGISTER" ]]; then
        "$LSREGISTER" -u "$APP_BUNDLE" >/dev/null 2>&1 || true
    fi
    rm -rf "$APP_BUNDLE"
fi

rm -rf "$HOME/.local/share/readpop"
rm -f "$HOME/.local/bin/readpop"
rm -rf "$HOME/Library/Services/ReadPop.workflow"
rm -rf "$HOME/Library/Services/ReadPop Clipboard.workflow"

if [[ "$PURGE_CONFIG" -eq 1 ]]; then
    rm -rf "$HOME/.config/readpop"
fi

if [[ "$PURGE_LIBRARY" -eq 1 ]]; then
    rm -rf "$HOME/Library/Application Support/ReadPop"
fi

/System/Library/CoreServices/pbs -flush >/dev/null 2>&1 || true
/System/Library/CoreServices/pbs -update >/dev/null 2>&1 || true

echo "ReadPop uninstalled cleanly."
