#!/usr/bin/env bash
set -euo pipefail

PURGE_CONFIG=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --purge-config)
            PURGE_CONFIG=1
            shift
            ;;
        -h|--help)
            echo "Usage: ./scripts/uninstall.sh [--purge-config]"
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            exit 1
            ;;
    esac
done

APP_BIN="$HOME/.local/share/readpop/ReadPop.app/Contents/MacOS/ReadPop"
if [[ -x "$HOME/.local/bin/readpop" ]]; then
    "$HOME/.local/bin/readpop" --stop || true
    "$HOME/.local/bin/readpop" --unbind-shortcut || true
    "$HOME/.local/bin/readpop" --unbind-shortcut --clipboard || true
elif [[ -x "$APP_BIN" ]]; then
    "$APP_BIN" --stop || true
    "$APP_BIN" --unbind-shortcut || true
    "$APP_BIN" --unbind-shortcut --clipboard || true
fi

rm -rf "$HOME/.local/share/readpop"
rm -f "$HOME/.local/bin/readpop"
rm -rf "$HOME/Library/Services/ReadPop.workflow"
rm -rf "$HOME/Library/Services/ReadPop Clipboard.workflow"

if [[ "$PURGE_CONFIG" -eq 1 ]]; then
    rm -rf "$HOME/.config/readpop"
fi

/System/Library/CoreServices/pbs -flush >/dev/null 2>&1 || true
/System/Library/CoreServices/pbs -update >/dev/null 2>&1 || true

echo "ReadPop uninstalled cleanly."
