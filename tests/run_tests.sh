#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/readpop_tests.XXXXXX")"
MOCK_PID=""

cleanup() {
    if [[ -n "${MOCK_PID:-}" ]] && kill -0 "$MOCK_PID" 2>/dev/null; then
        kill "$MOCK_PID" 2>/dev/null || true
        wait "$MOCK_PID" 2>/dev/null || true
    fi
    rm -rf "$WORK_DIR"
}
trap cleanup EXIT

echo "==> Checking shell script syntax..."
for script in "$ROOT_DIR"/scripts/*.sh; do
    bash -n "$script"
done

echo "==> Starting local offline Mock OpenAI-Compatible TTS server..."
READY_FILE="$WORK_DIR/mock_url.txt"
python3 "$ROOT_DIR/tests/mock_openai_server.py" --ready-file "$READY_FILE" >"$WORK_DIR/mock_server.log" 2>&1 &
MOCK_PID=$!

for _ in $(seq 1 50); do
    if [[ -s "$READY_FILE" ]]; then
        break
    fi
    if ! kill -0 "$MOCK_PID" 2>/dev/null; then
        echo "FAIL: Mock OpenAI server exited prematurely:" >&2
        cat "$WORK_DIR/mock_server.log" >&2 || true
        exit 1
    fi
    sleep 0.1
done

if [[ ! -s "$READY_FILE" ]]; then
    echo "FAIL: Timed out waiting for Mock OpenAI server to bind" >&2
    cat "$WORK_DIR/mock_server.log" >&2 || true
    exit 1
fi

MOCK_URL="$(cat "$READY_FILE")"
echo "    Mock server listening at $MOCK_URL (PID=$MOCK_PID)"

echo "==> Compiling Swift 6 unit test suite (warnings-as-errors)..."
TEST_BIN="$WORK_DIR/readpop_unit_tests"
/usr/bin/swiftc \
    -swift-version 6 \
    -warnings-as-errors \
    -framework AppKit \
    -framework AVFoundation \
    -framework UniformTypeIdentifiers \
    -lcompression \
    -lxml2 \
    -o "$TEST_BIN" \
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
    "$ROOT_DIR/Sources/CLIDispatcher.swift" \
    "$ROOT_DIR/tests/UnitTests.swift"

echo "==> Running unit & integration tests..."
READPOP_MOCK_URL="$MOCK_URL" "$TEST_BIN"
