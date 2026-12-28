<div align="center">

# ReadPop

**Select text or files (EPUB, Markdown, TXT) anywhere on macOS. Press `⌃S`. Listen in a crisp native floating reader.**

[![CI](https://github.com/StudentWenhua/ReadPop/actions/workflows/ci.yml/badge.svg)](https://github.com/StudentWenhua/ReadPop/actions/workflows/ci.yml)
![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple&logoColor=white)
![Swift Native](https://img.shields.io/badge/Swift-Native%20AppKit-F05138?logo=swift&logoColor=white)
[![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg)](LICENSE)

[简体中文](README.zh-CN.md) · [TTS Providers](docs/PROVIDERS.md) · [Contributing](CONTRIBUTING.md)

</div>

<p align="center">
  <img src="docs/assets/demo.gif" alt="ReadPop live follow-along, EPUB & Library demo" width="760" />
</p>
<p align="center">
  <img src="docs/assets/light.png" alt="ReadPop Light Mode — Reader & Chapters" width="375" />
  <img src="docs/assets/dark.png" alt="ReadPop Dark Mode — Built-in Library" width="375" />
</p>

**ReadPop** is a lightweight, pure native Swift / AppKit TTS reader for macOS. No Electron, no Python launcher, no background daemon, and no subscription — select text or a file (`.epub`, `.md`, `.txt`, or any plain text) anywhere on macOS, press **`Control + S`**, follow along with continuous scrolling and optically centered sentence highlighting, save long-form reads to your built-in **Library** with automatic chapter & sentence progress resume, and press **`Esc`** to exit cleanly.

---

## 30-Second Quick Start

### 1. Install

Requires **macOS 14+** with Xcode Command Line Tools (`xcode-select --install`; full Xcode is **not** needed).

```bash
# 1. Install the default free neural TTS backend (optional if using OpenAI/local TTS)
uv tool install edge-tts
# or: pipx install edge-tts

# 2. Clone, compile locally (~4s), register macOS Services, and auto-bind Control + S / Control + Shift + S
git clone https://github.com/StudentWenhua/ReadPop.git
cd ReadPop
./scripts/install.sh
export PATH="$HOME/.local/bin:$PATH"  # Make readpop available in this shell
```

`install.sh` compiles `~/Applications/ReadPop.app`, links `~/.local/bin/readpop`, registers native macOS Services and document types (with `LSHandlerRank = Alternate` so default file associations stay untouched), **binds `Control + S` (`⌃S`) for selections and `Control + Shift + S` (`⌃⇧S`) for clipboard** if available, and runs `readpop --doctor`.

### 2. Use It Anywhere

1. **Select text** in any app or **select a file** (`.epub`, `.md`, plain text) in Finder and press **`Control + S` (`⌃S`)** — or **copy text / a file** anywhere and press **`Control + Shift + S` (`⌃⇧S`)** to read the clipboard. You can also drag files onto ReadPop, use Finder **Open With**, or open **ReadPop** via Spotlight to browse your **Library**.
2. The floating reader pops up and begins speaking immediately.
3. Press **`Space`** to pause/resume, **click any sentence** to jump, use the top-right bookmark/Library icons to save & resume books, **`[` / `]`** for `0.5×`–`3.0×` speed, **`⋯`** for text size (`12–28 pt`) / UI language / config, or **`Esc`** to close with zero background processes left behind.

> [!NOTE]
> **If `⌃S` or `⌃⇧S` doesn't trigger immediately in an already-open app:** Switch apps once (or reopen that app) so macOS reloads updated Services shortcuts. In Electron panes or custom PDF viewers that don't expose selections to macOS Services, copy the text and press **`Control + Shift + S` (`⌃⇧S`)** (or run `readpop --clipboard`).

<details>
<summary><strong>Want to change or manually verify the global shortcuts?</strong></summary>

#### Option A — Change in 1 second from Terminal (recommended)

```bash
readpop --bind-shortcut "control+l"
readpop --bind-shortcut "control+shift+l" --clipboard
```

#### Option B — Change manually in macOS System Settings

1. Jump straight to Keyboard Settings from Terminal (or open **System Settings → Keyboard**):
   ```bash
   open "x-apple.systempreferences:com.apple.Keyboard-Settings.extension"
   ```
2. Click **Keyboard Shortcuts…**, then select **Services** in the left sidebar.
3. Expand **`Text`** for **ReadPop** (`⌃S`) and **`General`** for **ReadPop Clipboard** (`⌃⇧S`), and make sure their checkboxes are enabled.
4. **Double-click the shortcut field on the far right** of the row (where it shows `⌃S`, `⌃⇧S`, or `none`), press your new key combination, and click **Done**.
5. Switch apps once so macOS picks up the updated shortcut.

> **Avoid bare `Option + Letter` (e.g. `⌥S`):** macOS text inputs intercept `Option + Letter` to type special characters (like `ß`) before Services receive the keystroke. `Control + S` (`⌃S`) avoids this and never conflicts with `⌘S`.
>
> Official Apple reference: [Use services in apps on Mac (Apple Support)](https://support.apple.com/guide/mac-help/use-services-in-apps-mchlp1012/mac).

</details>

---

## Why ReadPop?

| Solution | Global select-to-speak | Natural neural voices | Follow-along highlight & pause | Footprint | Cost |
| :--- | :---: | :---: | :---: | :--- | :--- |
| macOS Speak Selection | Yes | Mechanical (Siri / Compact) | Basic | Built-in | Free |
| Speechify / NaturalReader | Yes | Yes | Yes | Heavy app + background agents | Paid subscription |
| Bare `edge-tts` CLI | Via DIY script | Yes | No UI / No pause | Tiny | Free |
| **ReadPop** | **Yes (Auto-bound `⌃S` + CLI)** | **Yes (Pluggable TTS)** | **Zero-reflow + EPUB & Library** | **~1.5 MB native, zero daemon** | **Open Source (GPL-3.0)** |

## Highlights

- **EPUB, Markdown & Large TXT Reading + Self-Contained Library**: Pure-Swift zero-dependency EPUB 2/3 & Apple Books `.epub/` parser (lazy ZIP decompression via Apple `Compression` + system `libxml2`) and lazy chapter-paged TXT reader (up to 100 MB with automatic chapter indexing), continuous sliding-window scrolling across chapters, searchable hierarchical Table of Contents, and a built-in **Library** (open via Spotlight or top-right icon) that keeps a self-contained copy and resumes your exact chapter & sentence even if the original file is moved or deleted.
- **Native macOS Craft**: Built on `NSPanel` and `NSVisualEffectView` with crisp Light/Dark Mode adaptation, `LSUIElement` (no Dock clutter), saved window geometry, and an unobtrusive **`⋯`** menu for text size, live **8-language UI** (`en`, `zh-Hans`, `zh-Hant`, `ja`, `ko`, `es`, `fr`, `de`), and opening `config.json`.
- **Zero-Reflow Follow-Along**: Keeps natural paragraph rhythm, dims completed sentences, optically centers text inside per-line rounded highlight pills (even across multi-line wraps), previews sentence boundaries on hover, and yields auto-scroll whenever you scroll manually.
- **Real Playback Control**: Instant `Space` pause/resume via `AVAudioPlayer`, click any sentence to jump, sentence/paragraph stepping, `0.5×`–`3.0×` live speed control, unified `Name (CODE)` voices (`Emma (EN)`, `Yunxi (ZH)`, `Nanami (JA)`, etc.), and parallel lookahead prefetch.
- **Markdown-Aware Cleaner**: Strips YAML frontmatter, Obsidian `[[wikilinks]]`, Markdown links, headings, tables, and emphasis symbols automatically so technical docs and notes read like natural prose.
- **Pluggable, CI-Verified TTS Backends**: Ships with `edge-tts` (free, zero API key), standard `openai-compatible` HTTP TTS (OpenAI, SiliconFlow, local Kokoro-FastAPI, LocalAI, etc.), and a shell-injection-safe custom `command` provider.

---

## For AI Agents & Automation

ReadPop is designed to be discovered, installed, configured, and verified non-interactively by AI coding agents (Claude Code, Codex, Cursor, Antigravity, etc.):

```bash
# Non-interactive install (compiles Swift app, registers macOS Services, binds Control + S & Control + Shift + S)
./scripts/install.sh

# Exit 0 means the binary and backend passed local checks. Inspect services for the shortcut.
readpop --doctor --json

# Verify launch, text handoff, and shutdown of the installed CLI
./tests/smoke_test.sh
```

**Install & CLI options:**

```bash
./scripts/install.sh --shortcut "control+l"   # Install with a custom global shortcut
./scripts/install.sh --no-shortcut            # Skip automatic pbs shortcut binding
./scripts/install.sh --skip-service           # CLI + app bundle only

readpop --doctor                              # Human-readable environment diagnostics
readpop --doctor --json                       # JSON diagnostics for agents & scripts
readpop --bind-shortcut "control+l"           # Change global selection shortcut
readpop --bind-shortcut "control+shift+l" --clipboard  # Change global clipboard shortcut
readpop book.epub                             # Read an EPUB, Markdown, or plain-text file
readpop --library                             # Open the Library view directly
readpop --clipboard                           # Read current clipboard text or file directly
readpop --text "Read this sentence."          # Read literal text directly
echo "Piped text." | readpop                  # Read stdin (falls back to clipboard if empty)
readpop --stop                                # Stop playback and close panel
readpop --config                              # Open ~/.config/readpop/config.json
readpop --config-path                         # Print config path
readpop --version                             # Print version
```

---

## Keyboard Shortcuts

| Shortcut | Action |
| :--- | :--- |
| `Control + S` *(global)* | Open & read selected text or selected file / switch selection / toggle pause on same item |
| `Control + Shift + S` *(global)* | Open & read copied text or copied file from clipboard |
| `Space` | Pause / Resume |
| Click any sentence | Jump immediately to that sentence |
| Drag / Double-click + `⌘C` | Select text and copy (`⌘C` with no selection copies current sentence; `⌘A` selects all) |
| `←` / `→` | Previous sentence (restarts current if >1.8s elapsed) / Next sentence (crosses chapters seamlessly) |
| `↑` / `↓` | Previous / Next paragraph (crosses chapters seamlessly) |
| `[` / `]` | Decrease / Increase speed (`0.5×` – `3.0×`, step `0.25×`) |
| `⌘+` / `⌘-` / `⌘0` | Increase / Decrease / Reset text size (`12–28 pt`) |
| `⌘,` | Open `~/.config/readpop/config.json` |
| `Esc` / `⌘W` / `⌘Q` | Return from Library to Reader (`Esc`), or stop playback and close panel |

---

## Configuration & TTS Providers

Preferences live in `~/.config/readpop/config.json`. Click **`⋯` → Open Config File…** (or press `⌘,` / run `readpop --config`) to edit, or switch UI language live from the **`⋯`** menu.

```json
{
  "provider": "edge-tts",
  "voice": "en-US-EmmaMultilingualNeural",
  "speed": 1.0,
  "font_size": 16,
  "always_on_top": true,
  "language": "auto"
}
```

- `"language"` accepts `"auto"` (follows macOS system language) or any of `en`, `zh-Hans`, `zh-Hant`, `ja`, `ko`, `es`, `fr`, `de`.
- Supported TTS providers (see **[docs/PROVIDERS.md](docs/PROVIDERS.md)** for full copy-pasteable configs):
  1. **`edge-tts`** — Free online neural voices after installing the CLI, zero API key required.
  2. **`openai-compatible`** — Standard `POST {base_url}/audio/speech` with `env:VAR_NAME` secrets. Works with OpenAI TTS, SiliconFlow, local Kokoro-FastAPI, LocalAI, One-API, etc.
  3. **`command`** — Safe `argv` template or `shell_command` with `READPOP_*` environment variables for any local engine (Piper, MLX, custom scripts).

---

## Troubleshooting & FAQ

<details>
<summary><strong>Run <code>readpop --doctor</code> first</strong></summary>

`readpop --doctor` inspects your binary, `config.json`, TTS backend, registered macOS Services, and bound shortcuts in one command, and prints exact next steps if anything is missing.

</details>

<details>
<summary><strong>Global shortcut <code>⌃S</code> doesn't trigger</strong></summary>

1. Run `readpop --doctor` to confirm the service is installed and bound to `Control + S (⌃S)`.
2. If you just installed ReadPop, switch apps once (or restart the active app) so macOS picks up the newly registered Services shortcut.
3. Avoid bare `Option + Letter` (e.g. `⌥S`), which macOS text fields intercept as special characters.
4. In Electron panes or PDF viewers that don't expose selections to macOS Services, copy the text and press **`Control + Shift + S` (`⌃⇧S`)** (or run `readpop --clipboard`).

</details>

<details>
<summary><strong><code>edge-tts</code> binary not found or blocked by network/proxy</strong></summary>

Install `edge-tts` with `uv tool install edge-tts` (or `pipx install edge-tts`). If it's in a custom path, set `"edge_tts_bin"` in `~/.config/readpop/config.json`. If you are offline or behind a restrictive firewall, switch to a local `openai-compatible` server (Kokoro-FastAPI / LocalAI) or a local `command` engine — see [docs/PROVIDERS.md](docs/PROVIDERS.md).

</details>

---

## Uninstall

```bash
./scripts/uninstall.sh                  # Remove app & Services (keeps config and Library)
./scripts/uninstall.sh --purge-config   # Also delete ~/.config/readpop
./scripts/uninstall.sh --purge-library  # Also delete ~/Library/Application Support/ReadPop
```

## Development

```bash
./scripts/build.sh        # Compile ./build/ReadPop.app (Swift 6, warnings-as-errors)
./tests/run_tests.sh      # Run offline unit, Mock HTTP, shortcut, and leak tests (CI)
./tests/smoke_test.sh     # Run live macOS launch / SIGUSR1 handoff / cleanup check
```

See [CONTRIBUTING.md](CONTRIBUTING.md) for codebase layout and contribution guidelines.

## Notice

The default `edge-tts` provider uses Microsoft Edge's online read-aloud service and is intended strictly for personal accessibility and reading assistance. For commercial or high-volume usage, configure a licensed `openai-compatible` endpoint or a local `command` TTS engine.

## License

Copyright © 2026 [StudentWenhua](https://github.com/StudentWenhua). Licensed under the [GNU General Public License v3.0](LICENSE).
