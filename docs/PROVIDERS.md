# TTS Providers Guide

ReadPop reads its configuration from `~/.config/readpop/config.json`. Press **`⌘,`** inside the ReadPop window or run `readpop --config` in your terminal to open it directly.

ReadPop supports three TTS providers:

1. [`edge-tts`](#1-edge-tts-default) — Free online neural voices after installing the CLI, zero API key required.
2. [`openai-compatible`](#2-openai-compatible) — Standard `POST {base_url}/audio/speech` for OpenAI, SiliconFlow, local Kokoro-FastAPI, LocalAI, One-API, and other compatible servers.
3. [`command`](#3-command-custom--local-tts) — Run any local engine or custom script (Piper, MLX, MiniMax/Doubao wrapper scripts, etc.) safely without shell-injection hazards.

> [!NOTE]
> All examples below also support `"language": "auto"` (or `en`, `zh-Hans`, `zh-Hant`, `ja`, `ko`, `es`, `fr`, `de`) to control the ReadPop UI language (`"auto"` follows macOS System Settings).

---

## 1. `edge-tts` (Default)

Uses Microsoft Edge's online neural voices via the [`edge-tts`](https://github.com/rany2/edge-tts) CLI.

### Install `edge-tts`

```bash
uv tool install edge-tts
# or:
pipx install edge-tts
```

### Example Configuration

```json
{
  "provider": "edge-tts",
  "voice": "en-US-EmmaMultilingualNeural",
  "speed": 1.0,
  "font_size": 16,
  "always_on_top": true,
  "language": "auto",
  "edge_tts_bin": "/Users/you/.local/bin/edge-tts"
}
```

> If `edge_tts_bin` is omitted, ReadPop automatically checks `~/.local/bin/edge-tts`, `/opt/homebrew/bin/edge-tts`, `/usr/local/bin/edge-tts`, and then searches `PATH`.

### Discover More Voices

ReadPop includes curated voice presets across 8 languages in its toolbar dropdown, and you can set `"voice"` to any voice supported by `edge-tts`:

```bash
# List all available voices
edge-tts --list-voices

# Filter by language
edge-tts --list-voices | grep -E "zh-CN|en-US"
```

---

## 2. `openai-compatible`

Sends a standard OpenAI Text-to-Speech request:

```http
POST {base_url}/audio/speech
Authorization: Bearer <resolved api_key>
Content-Type: application/json

{
  "model": "...",
  "voice": "...",
  "input": "...",
  "speed": 1.25,
  "response_format": "mp3"
}
```

### Key Options

| Field | Description |
| :--- | :--- |
| `base_url` | API base URL without the trailing `/audio/speech` (default: `"https://api.openai.com/v1"`). |
| `api_key` | Use `"env:VAR_NAME"` to read from an environment variable at runtime instead of hardcoding secrets in `config.json` (default: `"env:OPENAI_API_KEY"`). Leave as `""` for unauthenticated local servers. |
| `model` | Model identifier expected by your endpoint (default: `"tts-1"`, or e.g. `"gpt-4o-mini-tts"`, `"kokoro"`). |
| `response_format` | Audio format returned by the server: `"mp3"` (default, compact) or `"wav"` (lowest latency on local servers). Both are decoded natively by `AVAudioPlayer`. |
| `timeout_seconds` | Optional HTTP request timeout in seconds (default: `30`). |
| `voices` | Optional list of voice IDs shown in ReadPop's toolbar voice dropdown. If omitted, ReadPop defaults to `["alloy", "echo", "fable", "onyx", "nova", "shimmer"]` (plus the active `"voice"` if custom). |

> [!TIP]
> **Using `env:VAR_NAME` with macOS Quick Actions:** GUI Quick Actions launched by macOS Services do not always inherit variables exported only in `~/.zshrc`. If you launch via `Control + S` and want `env:OPENAI_API_KEY` available to GUI services, set it with `launchctl setenv OPENAI_API_KEY "sk-..."` (or invoke ReadPop from your shell).

### Example A: OpenAI TTS

```json
{
  "provider": "openai-compatible",
  "voice": "nova",
  "speed": 1.25,
  "font_size": 16,
  "always_on_top": true,
  "language": "auto",
  "openai_compatible": {
    "base_url": "https://api.openai.com/v1",
    "api_key": "env:OPENAI_API_KEY",
    "model": "gpt-4o-mini-tts",
    "response_format": "mp3",
    "voices": [
      "alloy",
      "ash",
      "coral",
      "echo",
      "fable",
      "nova",
      "onyx",
      "sage",
      "shimmer"
    ]
  }
}
```

### Example B: SiliconFlow (硅基流动)

```json
{
  "provider": "openai-compatible",
  "voice": "FunAudioLLM/CosyVoice2-0.5B:alex",
  "speed": 1.25,
  "font_size": 16,
  "always_on_top": true,
  "language": "auto",
  "openai_compatible": {
    "base_url": "https://api.siliconflow.cn/v1",
    "api_key": "env:SILICONFLOW_API_KEY",
    "model": "FunAudioLLM/CosyVoice2-0.5B",
    "response_format": "mp3",
    "voices": [
      "FunAudioLLM/CosyVoice2-0.5B:alex",
      "FunAudioLLM/CosyVoice2-0.5B:anna",
      "FunAudioLLM/CosyVoice2-0.5B:bella",
      "FunAudioLLM/CosyVoice2-0.5B:benjamin"
    ]
  }
}
```

### Example C: Local Offline Server (Kokoro-FastAPI / LocalAI)

With a local model and server running, synthesis works offline without an API key:

```json
{
  "provider": "openai-compatible",
  "voice": "af_heart",
  "speed": 1.25,
  "font_size": 16,
  "always_on_top": true,
  "language": "auto",
  "openai_compatible": {
    "base_url": "http://127.0.0.1:8880/v1",
    "api_key": "",
    "model": "kokoro",
    "response_format": "wav",
    "voices": [
      "af_heart",
      "af_bella",
      "am_adam",
      "zf_xiaobei",
      "zm_yunxi"
    ]
  }
}
```

---

## 3. `command` (Custom & Local TTS)

For private/proprietary APIs (e.g., MiniMax, Doubao/Volcengine wrappers) or local engines (Piper, MLX-Audio, macOS `say`), use the `command` provider instead of hardcoding vendor-specific code into ReadPop.

ReadPop writes the current sentence to a temporary UTF-8 text file and invokes your executable or script to produce the audio file (`mp3` or `wav`).

You can configure `command` in two safe modes:

### Mode A: Direct `argv` Template (Recommended)

Executes the binary directly via `Process` **without spawning a shell**. Placeholders are substituted per-argument:

- `{text_file}` — path to UTF-8 file containing the sentence text
- `{out_file}` — destination path where your command must write audio (`mp3` or `wav`)
- `{voice}` — selected voice ID
- `{speed}` — numeric speed multiplier (e.g. `1.25`)
- `{rate}` — percentage delta string (e.g. `+25%`, `-25%`)

Example calling a custom script or local wrapper:

```json
{
  "provider": "command",
  "voice": "default",
  "speed": 1.25,
  "font_size": 16,
  "always_on_top": true,
  "language": "auto",
  "command": {
    "argv": [
      "/Users/you/.local/bin/my-tts-wrapper",
      "--input-file", "{text_file}",
      "--output-file", "{out_file}",
      "--voice", "{voice}",
      "--speed", "{speed}"
    ],
    "output_extension": "wav",
    "timeout_seconds": 30,
    "voices": ["default", "narrator"]
  }
}
```

### Mode B: `shell_command` with Environment Variables

When you need shell pipelines (e.g., piping `{text_file}` into `piper` or converting via `ffmpeg`), use `shell_command`. ReadPop passes all dynamic values strictly through environment variables:

| Environment Variable | Value |
| :--- | :--- |
| `READPOP_TEXT_FILE` | Path to UTF-8 text file containing the sentence |
| `READPOP_OUT_FILE` | Path where synthesized audio must be written |
| `READPOP_VOICE` | Active voice ID |
| `READPOP_SPEED` | Numeric speed multiplier (e.g. `1.5`) |
| `READPOP_RATE` | Percentage rate string (e.g. `+50%`) |

Example piping text into local **Piper** TTS:

```json
{
  "provider": "command",
  "voice": "/Users/you/voices/en_US-lessac-medium.onnx",
  "speed": 1.0,
  "font_size": 16,
  "always_on_top": true,
  "language": "auto",
  "command": {
    "shell_command": "piper --model \"$READPOP_VOICE\" --output_file \"$READPOP_OUT_FILE\" < \"$READPOP_TEXT_FILE\"",
    "output_extension": "wav",
    "timeout_seconds": 30,
    "voices": [
      "/Users/you/voices/en_US-lessac-medium.onnx",
      "/Users/you/voices/zh_CN-huayan-medium.onnx"
    ]
  }
}
```

> [!IMPORTANT]
> **Why ReadPop passes text via `READPOP_TEXT_FILE` and environment variables instead of interpolating raw text into a shell string:**
> Novels, code snippets, and technical docs frequently contain single quotes (`'`), double quotes (`"`), backticks (`` ` ``), `$()`, and semicolons. Substituting raw text directly into `/bin/sh -c` would break synthesis or cause shell command injection. Passing file paths and parameters via `READPOP_*` environment variables (or `argv` arrays) keeps arbitrary text 100% safe.
