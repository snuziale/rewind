# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What This Is

Rewind is a native macOS menu bar app (Swift, no Dock icon) that continuously records the screen and lets users save the last N seconds as an MP4 clip. It uses ScreenCaptureKit for capture, hardware HEVC compression for memory efficiency, and exports to H.264 MP4.

## Build & Run Commands

```bash
make build          # Release build
make build-debug    # Debug build
make run            # Build + launch
make install        # Build + copy to /Applications
make clean          # Remove build artifacts
make validate       # Check project structure & required files
make test           # Unit tests (swift test on the RewindCore package)
make lint           # SwiftLint (requires: brew install swiftlint)
make format         # swift-format (requires: brew install swift-format)
make icon           # Regenerate the app icon PNGs
scripts/package-release.sh 0.2.0   # Universal Release build → build/release/Rewind-0.2.0.dmg
```

Alternatively: `./scripts/build.sh build|run|validate|install`

Or open `Rewind.xcodeproj` in Xcode 15+ and build with Cmd+R.

Requirements: macOS 12.3+, Xcode 15+, Screen Recording permission granted.

## Commits

Use [Conventional Commits](https://www.conventionalcommits.org): `type(scope): summary`, with the scope optional.

- Types: `feat`, `fix`, `docs`, `refactor`, `perf`, `test`, `build`, `ci`, `chore`
- Summary in the imperative, lower case, no trailing full stop, 72 characters at most
- Breaking changes: `!` after the type or scope, plus a `BREAKING CHANGE:` footer
- Examples: `feat(settings): add open at login`, `fix(export): keep frame order across encoder restarts`, `ci: publish a disk image on version tags`

## Architecture

Full description: `docs/ARCHITECTURE.md`.

**Data flow:** ScreenRecorder (ScreenCaptureKit, 10–30 FPS) → FrameEncoder (HEVC) → FrameStore (rolling buffer) → snapshot → ClipExportJob (decode HEVC, write H.264 MP4)

**`Rewind/Core/`** — non-UI logic. Compiled into the app target directly and also exposed as the `RewindCore` SwiftPM library (`Package.swift`) so it can be unit-tested. Must not import SwiftUI or depend on app-layer types.

- **FrameStore.swift** — `CompressedFrame`, `FrameSnapshot`, and the lock-guarded rolling store. Invariants: first frame is a keyframe, timestamps strictly increase, eviction only on keyframe boundaries
- **CaptureTimeline.swift** — rebases stream timestamps onto one monotonic timeline that survives stream restarts
- **FrameEncoder.swift** — `VTCompressionSession` wrapper configured from capture size and the real capture rate; frames carry the encoder's `CMFormatDescription`
- **ClipExportJob.swift** — blocking, cancellable export; removes the partial file on failure. `ClipFormat.hevc` (default) copies the buffered samples into the MP4 with no re-encode; `.h264` decodes and re-encodes (`VTDecompressionSession` → `AVAssetWriter`), which is ~1–2 fps above 4096 px wide because H.264 falls back to software there. The copy path writes each frame with its own format description, so a buffer spanning encoder reconfigurations is still copied
- **RewindSettings.swift** — `@MainActor` settings singleton, `@Published` properties persisted to UserDefaults

**App layer (`Rewind/`)** — all `@MainActor`

- **RewindApp.swift** — `@main`, AppDelegate as composition root, permission flow, termination
- **ScreenRecorder.swift** — owns the `SCStream` and encoder; explicit `State` (idle/starting/recording/stopping); start/stop/restart are serialised through an operation queue; restarts itself on capture-rate or display changes
- **VideoExporter.swift** — runs `ClipExportJob`s in parallel (up to 3 at once, the rest queued) on a utility-QoS operation queue so exports never starve capture; publishes `activeExports`/`isExporting`/`progress`; gives each export a unique file name
- **ClipSaver.swift** — save use case (checks, snapshot, export) returning `Result<ExportResult, ClipSaver.Failure>`; no UI
- **MenuBarController.swift** — NSStatusItem (left-click saves, right-click opens menu), alerts, `UNUserNotificationCenter` notifications
- **RewindGlyph.swift** — the Rewind mark drawn in code; used for the menu bar icon and, via `make icon` (`scripts/generate-app-icon.swift`), for the app icon PNGs in `Assets.xcassets`
- **SettingsView.swift** — SwiftUI settings window (sidebar panes: General, Capture, Shortcut) bound to `RewindSettings`; `ShortcutRecorder` captures a new shortcut with a local event monitor; `SettingsWindow` handles ⌘W. Must compile for macOS 12.3 (no `.gradient`, no `View.fontWeight`)
- **LoginItem.swift** — "Open at login" via `SMAppService.mainApp` (macOS 13+; the row is hidden on 12). State is read from the system, not UserDefaults
- **KeyboardShortcutManager.swift** — global hotkey via Carbon `RegisterEventHotKey`; suspended while a shortcut is being recorded, publishes `registrationFailed`

## Key Patterns

- **Settings are observed per key** — subscribe to `settings.$clipDuration` etc. Do not observe `UserDefaults.didChangeNotification`. `@Published` emits in `willSet`: use the value passed to the sink, or `.receive(on: DispatchQueue.main)` before reading the property
- **Capture quality** — `CaptureQuality` (standard/high/maximum) picks point vs native pixel capture size and the buffer/export bitrates; `SCDisplay.width/height` are points, native size comes from `CGDisplayCopyDisplayMode`
- **One capture timeline** — the store outlives streams; never rebase timestamps per stream. The store is cleared whenever the display or the encoder configuration (size, frame rate, bitrate) changes, so it holds one format; restarts with unchanged settings keep it
- **Never wait on the main actor during termination** — `applicationWillTerminate` runs on the main thread and main-actor tasks are not serviced while terminating (`.terminateLater` included). Synchronous cleanup only
- **Blocking work stays off Swift concurrency threads** — export runs on a GCD queue and is bridged with a continuation
- **Strict concurrency is `complete`** (Swift 5 mode) — keep the build warning-free
- **New source files must be added to `Rewind.xcodeproj/project.pbxproj` by hand** — the project uses explicit file references, not synchronized folders
- **Testing** — `Core/` is covered by `Tests/RewindCoreTests` (including real encode/export with synthetic frames). ScreenRecorder, UI and the permission flow need a running app with screen recording permission
- **Releases** — pushing a `v*` tag runs `.github/workflows/release.yml`, which calls `scripts/package-release.sh` and publishes the DMG as a GitHub release. Signing and notarization happen only when the `DEVELOPER_ID_*` / `NOTARY_*` secrets exist; otherwise the build is ad-hoc signed. `ci.yml` runs validate, tests and a Debug build on pushes and PRs. Actions are pinned to commit hashes (release in a trailing comment). The release build is attested (`actions/attest-build-provenance`) and `scripts/install.sh` verifies that with `gh attestation verify` when the GitHub CLI is signed in
- **LSUIElement: true** in Info.plist — menu bar only, no Dock icon
- **Not sandboxed** — entitlements disable sandbox for global hotkey and screen recording access
