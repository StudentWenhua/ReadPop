#!/usr/bin/env bash
set -euo pipefail

LAUNCHER="${READPOP_BIN:-$HOME/.local/bin/readpop}"
TMP_BASE="${TMPDIR:-/tmp}"
TMP_BASE="${TMP_BASE%/}"

cleanup() {
    if [[ -x "$LAUNCHER" ]]; then
        "$LAUNCHER" --stop >/dev/null 2>&1 || true
    fi
}
trap cleanup EXIT

if [[ ! -x "$LAUNCHER" ]]; then
    echo "FAIL: Native launcher not found or not executable at $LAUNCHER" >&2
    echo "      Run ./scripts/install.sh first (or set READPOP_BIN)." >&2
    exit 1
fi

echo "[1/5] Checking native Swift CLI (--version & --help)..."
VERSION_OUT="$("$LAUNCHER" --version)"
if [[ "$VERSION_OUT" != "ReadPop 0.3.3" ]]; then
    echo "FAIL: expected 'ReadPop 0.3.3', got '$VERSION_OUT'" >&2
    exit 1
fi
"$LAUNCHER" --help >/dev/null
echo "      CLI verified: $VERSION_OUT"

echo "[2/5] Launching ReadPop with sample Markdown..."
"$LAUNCHER" --stop >/dev/null 2>&1 || true
printf '## ReadPop Smoke Test\n\nHighlight any paragraph on macOS and press Control + S. The native floating reader opens with optically centered sentence highlighting.\n\n中英混排同样顺滑，点击任意句子即可即时跳转。' | "$LAUNCHER" --bg

PID1=""
for _ in $(seq 1 40); do
    PID1="$(cat /tmp/readpop_app.pid 2>/dev/null || true)"
    if [[ -n "$PID1" ]] && kill -0 "$PID1" 2>/dev/null; then
        break
    fi
    sleep 0.1
done

if [[ -z "$PID1" ]] || ! kill -0 "$PID1" 2>/dev/null; then
    echo "FAIL: ReadPop did not start cleanly" >&2
    exit 1
fi
echo "      Running PID=$PID1"

echo "[3/5] Testing single-instance SIGUSR1 handoff..."
printf 'Second selection payload to verify single-instance SIGUSR1 handoff keeps the same process.' | "$LAUNCHER" --bg
sleep 0.8
PID2="$(cat /tmp/readpop_app.pid 2>/dev/null || true)"
if [[ "$PID1" != "$PID2" ]] || ! kill -0 "$PID2" 2>/dev/null; then
    echo "FAIL: expected same live PID ($PID1), got ($PID2)" >&2
    exit 1
fi
echo "      Handoff verified (PID=$PID2)"

echo "[4/5] Testing direct file handoff (Markdown file)..."
SAMPLE_MD="$(mktemp "${TMP_BASE}/readpop_smoke_XXXXXX.md")"
printf '# Smoke File\n\nOpening a local Markdown file directly through ReadPop.\n' > "$SAMPLE_MD"
"$LAUNCHER" "$SAMPLE_MD"
sleep 0.8
PID3="$(cat /tmp/readpop_app.pid 2>/dev/null || true)"
rm -f "$SAMPLE_MD"
if [[ "$PID1" != "$PID3" ]] || ! kill -0 "$PID3" 2>/dev/null; then
    echo "FAIL: expected same live PID ($PID1) after file handoff, got ($PID3)" >&2
    exit 1
fi
echo "      File handoff verified (PID=$PID3)"

echo "[5/5] Testing graceful stop & cleanup..."
"$LAUNCHER" --stop
sleep 0.6

if [[ -f /tmp/readpop_app.pid ]]; then
    echo "FAIL: leftover PID file /tmp/readpop_app.pid" >&2
    exit 1
fi

if kill -0 "$PID1" 2>/dev/null || [[ -e /tmp/readpop_payload.json ]]; then
    echo "FAIL: reader process or selection payload survived --stop" >&2
    exit 1
fi

shopt -s nullglob
LEFTOVER_DIRS=()
for d in "${TMP_BASE}/readpop_ui_${PID1}" "${TMP_BASE}/readpop_ui_${PID1}_"*; do
    if [[ -d "$d" ]]; then
        LEFTOVER_DIRS+=("$d")
    fi
done
shopt -u nullglob
if [[ ${#LEFTOVER_DIRS[@]} -gt 0 ]]; then
    echo "FAIL: leftover temp directories: ${LEFTOVER_DIRS[*]}" >&2
    exit 1
fi

echo "PASS: all smoke checks succeeded."
