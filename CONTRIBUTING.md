# Contributing to ReadPop

Thank you for your interest in contributing to ReadPop! ReadPop is designed to stay small, fast, native, and easy to inspect.

## Repository Layout

```text
ReadPop/
├── Sources/                     # Pure Swift 6 / AppKit source files (zero third-party deps)
│   ├── main.swift               # Entry point, AppDelegate & native NSServices handlers
│   ├── CLIDispatcher.swift      # Built-in CLI dispatcher, --doctor & pbs shortcut binding
│   ├── Config.swift             # ~/.config/readpop/config.json schema & persistence
│   ├── Localization.swift       # Auto-detected 8-language UI strings & unified voice presets
│   ├── TextSegmenter.swift      # Markdown cleaner, styled blocks & CJK/EN sentence splitter
│   ├── ZipArchive.swift         # Lazy ZIP reader (Apple Compression) & Apple Books .epub/ container
│   ├── EPUBParser.swift         # W3C EPUB 2/3 & DPUB-ARIA parser (system libxml2)
│   ├── MarkdownParser.swift     # CommonMark/GFM structured parser & heading TOC
│   ├── PagedTextBook.swift      # Lazy chapter-paged plain-text reader (up to 100 MB)
│   ├── DocumentLoader.swift     # Unified file/snippet classifier, encoding & Trash/permission checks
│   ├── LibraryStore.swift       # Atomic library.json + self-contained managed copies (0600)
│   ├── ReadingSession.swift     # Multi-chapter lifecycle, auto-advance & progress resume
│   ├── ChapterWindowModel.swift # Continuous sliding-window chapter canvas model
│   ├── TTSProviders.swift       # edge-tts, openai-compatible & command providers
│   ├── TTSEngine.swift          # Playback state machine, prefetch queue & bounded audio cache
│   ├── TOCPopover.swift         # Searchable hierarchical Table of Contents popover
│   ├── LibraryView.swift        # Built-in Library list view with search & hover tracking
│   └── ReaderWindow.swift       # Floating NSPanel UI, continuous scroll & zero-reflow canvas
├── Resources/
│   └── AppIcon.icns             # Native macOS application icon
├── scripts/
│   ├── build.sh                 # Compiles ReadPop.app with swiftc (Swift 6, macOS 14.0 target)
│   ├── install.sh               # Builds, links ~/.local/bin/readpop, registers Services & shortcuts
│   └── uninstall.sh             # Cleanly removes app bundle, CLI, Services & shortcut entries
├── tests/
│   ├── run_tests.sh             # Offline unit, Mock HTTP server, document, Library & leak tests (CI)
│   └── smoke_test.sh            # Live macOS launch, SIGUSR1 handoff, and cleanup check
├── docs/
│   ├── PROVIDERS.md             # TTS provider configuration guide
│   └── assets/                  # Light/Dark screenshots & live demo GIF
└── .github/workflows/ci.yml     # macOS GitHub Actions CI (`macos-latest`)
```

## Local Development

### Prerequisites

- macOS 14+ (Sonoma, Sequoia, or Tahoe)
- Xcode Command Line Tools (`xcode-select --install`) — full Xcode is not required.

### Build

```bash
./scripts/build.sh
./build/ReadPop.app/Contents/MacOS/ReadPop --version
```

The build compiles all files in `Sources/` directly with `swiftc` into `./build/ReadPop.app` in a few seconds.

### Run Tests

Run the offline automated suite (same suite executed in CI):

```bash
./tests/run_tests.sh
```

Run the live macOS smoke test (launches `ReadPop.app`, verifies single-instance `SIGUSR1` handoff, and cleans up):

```bash
./tests/smoke_test.sh
```

## Coding & Design Guidelines

- **Native & Dependency-Free**: Stick to Apple system frameworks and libraries (`Foundation`, `AppKit`, `AVFoundation`, `Compression`, `libxml2`). Avoid adding third-party runtime dependencies or background daemons.
- **Swift 6 Strict Concurrency & Zero Warnings**: Keep code clean under strict concurrency checks (`Sendable`, `@MainActor`, explicit actor/lock boundaries) and resolve all compiler warnings before opening a PR.
- **Zero Resource Leaks**: Any spawned subprocess, temporary audio file, timer, or observer must be cleaned up reliably across rapid jump, hot-reload, cancellation, and quit paths.
- **Verified Providers Only**: Do not hardcode unverified proprietary vendor APIs into `Sources/`. Most cloud and self-hosted engines work out of the box via `openai-compatible`, and custom/local pipelines can be integrated safely via the `command` provider. Any change to built-in providers must include offline automated tests (e.g., against a local mock HTTP server or stub script).
- **Localized User-Facing Changes**: New UI strings must cover all cases of `AppLanguage` in `Sources/Localization.swift`. If your change affects shortcuts, CLI flags, or configuration options, update both `README.md` and `README.zh-CN.md` (and `docs/PROVIDERS.md` if applicable).

## Pull Request Checklist

- [ ] `./scripts/build.sh` succeeds with zero warnings.
- [ ] `./tests/run_tests.sh` passes completely.
- [ ] `./tests/smoke_test.sh` passes on macOS (for UI, IPC, or lifecycle changes).
- [ ] New behavior is covered by tests where practical.
- [ ] User-facing documentation (`README.md`, `README.zh-CN.md`, `docs/PROVIDERS.md`) is updated if needed.
- [ ] Changes are focused and commit messages clearly explain *why*.
