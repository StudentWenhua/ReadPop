#!/usr/bin/env python3
"""Offline local loopback mock server for OpenAI-compatible TTS API tests."""

from __future__ import annotations

import argparse
import http.server
import json
import os
import signal
import struct
import sys
import threading
import time
from typing import Any


def make_silent_wav(duration_seconds: float = 0.08, sample_rate: int = 16000) -> bytes:
    """Build a tiny valid 16-bit mono PCM WAV file in memory."""
    num_channels = 1
    bits_per_sample = 16
    num_samples = max(1, int(sample_rate * duration_seconds))
    byte_rate = sample_rate * num_channels * (bits_per_sample // 8)
    block_align = num_channels * (bits_per_sample // 8)
    data_size = num_samples * block_align
    riff_size = 36 + data_size

    header = struct.pack(
        "<4sI4s4sIHHIIHH4sI",
        b"RIFF",
        riff_size,
        b"WAVE",
        b"fmt ",
        16,  # PCM chunk size
        1,  # PCM format
        num_channels,
        sample_rate,
        byte_rate,
        block_align,
        bits_per_sample,
        b"data",
        data_size,
    )
    return header + (b"\x00" * data_size)


SILENT_WAV = make_silent_wav()
DEBUG_LOG = os.environ.get("READPOP_MOCK_DEBUG") == "1"


class MockTTSServer(http.server.ThreadingHTTPServer):
    allow_reuse_address = True
    daemon_threads = True

    def __init__(self, server_address: tuple[str, int]) -> None:
        super().__init__(server_address, MockTTSHandler)
        self.state_lock = threading.Lock()
        self.last_request: dict[str, Any] | None = None
        self.stop_event = threading.Event()


class MockTTSHandler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server: MockTTSServer

    def log_message(self, format: str, *args: Any) -> None:
        if DEBUG_LOG:
            super().log_message(format, *args)

    def _send_bytes(
        self,
        status: int,
        payload: bytes,
        content_type: str = "application/octet-stream",
    ) -> None:
        try:
            self.send_response(status)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(payload)))
            self.send_header("Connection", "close")
            self.end_headers()
            if payload:
                self.wfile.write(payload)
                self.wfile.flush()
        except (BrokenPipeError, ConnectionResetError):
            pass

    def _send_json(self, status: int, obj: Any) -> None:
        raw = json.dumps(obj).encode("utf-8")
        self._send_bytes(status, raw, "application/json")

    def do_GET(self) -> None:
        if self.path == "/health":
            self._send_bytes(200, b"ok", "text/plain")
            return

        if self.path == "/_last_request":
            with self.server.state_lock:
                snapshot = self.server.last_request
            self._send_json(200, snapshot if snapshot is not None else {})
            return

        self._send_json(404, {"error": {"message": f"Unknown GET path: {self.path}"}})

    def do_POST(self) -> None:
        content_length = int(self.headers.get("Content-Length", "0") or "0")
        raw_body = self.rfile.read(content_length) if content_length > 0 else b""
        try:
            parsed_body = json.loads(raw_body.decode("utf-8")) if raw_body else None
        except Exception:
            parsed_body = None

        auth_header = self.headers.get("Authorization")
        content_type = self.headers.get("Content-Type")

        with self.server.state_lock:
            self.server.last_request = {
                "path": self.path,
                "authorization": auth_header,
                "content_type": content_type,
                "body": parsed_body,
            }

        if self.path in ("/v1/audio/speech", "/audio/speech"):
            self._send_bytes(200, SILENT_WAV, "audio/wav")
            return

        if self.path == "/auth/audio/speech":
            self._send_json(
                401,
                {"error": {"message": "Invalid API key provided", "type": "invalid_request_error"}},
            )
            return

        if self.path == "/ratelimit/audio/speech":
            self._send_json(
                429,
                {"error": {"message": "Rate limit exceeded, please retry later"}},
            )
            return

        if self.path == "/error500/audio/speech":
            self._send_json(
                500,
                {"error": {"message": "Upstream synthesizer failed unexpectedly"}},
            )
            return

        if self.path == "/empty/audio/speech":
            self._send_bytes(200, b"", "audio/wav")
            return

        if self.path == "/slow/audio/speech":
            deadline = time.monotonic() + 5.0
            while time.monotonic() < deadline and not self.server.stop_event.is_set():
                time.sleep(0.05)
            if not self.server.stop_event.is_set():
                self._send_bytes(200, SILENT_WAV, "audio/wav")
            return

        self._send_json(404, {"error": {"message": f"Unknown POST path: {self.path}"}})


def main() -> int:
    parser = argparse.ArgumentParser(description="Mock OpenAI-compatible TTS HTTP server")
    parser.add_argument(
        "--ready-file",
        help="Write the bound base URL (http://127.0.0.1:<port>) atomically to this file once listening.",
    )
    args = parser.parse_args()

    server = MockTTSServer(("127.0.0.1", 0))
    port = server.server_address[1]
    base_url = f"http://127.0.0.1:{port}"

    def handle_signal(_signum: int, _frame: Any) -> None:
        server.stop_event.set()
        threading.Thread(target=server.shutdown, daemon=True).start()

    signal.signal(signal.SIGTERM, handle_signal)
    signal.signal(signal.SIGINT, handle_signal)

    if args.ready_file:
        tmp_path = f"{args.ready_file}.tmp.{os.getpid()}"
        with open(tmp_path, "w", encoding="utf-8") as fh:
            fh.write(base_url)
        os.replace(tmp_path, args.ready_file)

    print(base_url, flush=True)
    try:
        server.serve_forever(poll_interval=0.1)
    finally:
        server.server_close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
