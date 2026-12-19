# Architecture — Rewind

Rewind is a macOS menu bar app that continuously captures one display, keeps the
last few seconds as HEVC in memory, and writes them to an H.264 MP4 on demand.

## Layout

```
Rewind/
├── Core/                        Non-UI logic. Also built as the RewindCore
│   ├── FrameStore.swift         SwiftPM library so it can be unit-tested.
│   ├── CaptureTimeline.swift
│   ├── FrameEncoder.swift
│   ├── ClipExportJob.swift
│   └── RewindSettings.swift
├── RewindApp.swift              @main, AppDelegate (composition root)
├── ScreenRecorder.swift         ScreenCaptureKit capture, recorder state
├── VideoExporter.swift          Main-actor wrapper around ClipExportJob
├── ClipSaver.swift              "Save the last N seconds" use case
├── MenuBarController.swift      Status item, menu, alerts, notifications
├── SettingsView.swift           SwiftUI settings window
└── KeyboardShortcutManager.swift  Global hotkey (Carbon)
Tests/RewindCoreTests/           Unit and pipeline tests (swift test)
Package.swift                    RewindCore library + tests
```

The Xcode app target compiles the `Core/` files directly; `Package.swift` exposes
the same files as a library purely for testing. There are no third-party
dependencies.

## Components

```mermaid
graph TB
    subgraph UI["App layer (main actor)"]
        AD[AppDelegate]
        MBC[MenuBarController]
        SV[SettingsView]
        KSM[KeyboardShortcutManager]
        CS[ClipSaver]
        SR[ScreenRecorder]
        VE[VideoExporter]
    end

    subgraph Core["RewindCore (thread-safe, testable)"]
        RS[RewindSettings]
        TL[CaptureTimeline]
        FE[FrameEncoder]
        FS[FrameStore]
        JOB[ClipExportJob]
    end

    SCK[ScreenCaptureKit] -->|pixel buffers| SR
    SR -->|rebase timestamps| TL
    SR -->|encode| FE
    FE -->|CompressedFrame| FS

    KSM -->|hotkey| MBC
    MBC -->|saveClip| CS
    CS -->|snapshot| FS
    CS -->|export| VE
    VE -->|run on export queue| JOB
    JOB --> MP4[(MP4 file)]

    RS -.->|per-key publishers| SR
    RS -.-> KSM
    RS -.-> MBC
    RS -.-> AD
    SV -->|bindings| RS
    AD -->|creates and wires| MBC
```

| Component | Responsibility |
|-----------|----------------|
| `FrameStore` | Rolling store of compressed frames. Always starts on a keyframe, only accepts advancing timestamps, evicts on keyframe boundaries, hands out immutable snapshots. |
| `CaptureTimeline` | Maps stream timestamps onto one strictly increasing timeline that survives stream restarts. |
| `FrameEncoder` | Real-time HEVC `VTCompressionSession`, configured from the capture size and the actual capture rate. Emits `CompressedFrame`s carrying the encoder's format description. |
| `ClipExportJob` | Blocking export of one snapshot: decode HEVC, re-encode H.264, write MP4. Cancellable; removes the partial file on failure. |
| `RewindSettings` | `@Published` settings persisted to UserDefaults. |
| `ScreenRecorder` | Owns the `SCStream`, the encoder and the recorder state. Serialises start/stop/restart and retries transient failures. |
| `VideoExporter` | Runs `ClipExportJob`s in parallel (up to three at once, further ones queue) at utility QoS, each on its own immutable snapshot; publishes `activeExports`, `isExporting` and `progress`. |
| `ClipSaver` | Preconditions, snapshot and export for a save request; returns a typed result with no UI. |
| `MenuBarController` | Status item and menu; presents save results as notifications and alerts. |
| `KeyboardShortcutManager` | Registers the global hotkey and re-registers when the shortcut settings change. Suspended while the settings panel records a new shortcut; publishes `registrationFailed` so the panel can say when macOS refuses one. |
| `AppDelegate` | Creates and wires everything; launch, permission flow, termination. |

## Capture pipeline

1. ScreenCaptureKit delivers a frame on the capture queue.
2. `CaptureStreamOutput` (private to `ScreenRecorder`) rebases its timestamp on the
   `CaptureTimeline` and submits it to the `FrameEncoder`.
3. VideoToolbox calls back with the encoded sample; the encoder wraps it in a
   `CompressedFrame` and appends it to the `FrameStore`.
4. The store evicts frames older than `clipDuration + 5 s`, back to a keyframe.

The encoder produces a keyframe at least once per second, so trimming and
snapshots have one-second granularity. Frames are captured at the display's point
size (not Retina pixel size) at 10, 15, 24 or 30 FPS.

### One timeline

The store outlives individual streams: an error retry or a stop/start with
unchanged settings starts a new stream but keeps the buffered video. A change of
display, resolution, frame rate or quality clears it, so the buffer always holds
one encoder format and a clip is a plain copy of it. One `CaptureStreamOutput` (and
therefore one `CaptureTimeline`) serves every stream, so timestamps never restart.
While the source clock keeps advancing, a restart shows up as a real gap; if the
clock ever goes backwards the new frames are spliced directly after the old ones.
The store independently rejects any frame whose timestamp does not advance.

The buffer is cleared only when the capture source changes (a different display or
a different size), because one clip cannot mix frame sizes.

### Recorder state

```mermaid
stateDiagram-v2
    [*] --> idle
    idle --> starting: start() with permission
    starting --> recording: stream started
    starting --> idle: failed (retry scheduled)
    recording --> stopping: stop() / restart()
    recording --> idle: stream error (retry scheduled)
    stopping --> idle
```

`start()`, `stop()` and `restart()` are queued and run one at a time, so requests
that overlap across `await` points cannot interleave. Transient failures retry up
to 5 times with exponential backoff (2, 4, 8, 16, 32 s); a missing permission is
never retried.

## Saving a clip

```mermaid
sequenceDiagram
    participant U as User
    participant M as MenuBarController
    participant C as ClipSaver
    participant S as FrameStore
    participant E as VideoExporter
    participant J as ClipExportJob

    U->>M: click / hotkey
    M->>C: saveClip()
    C->>C: check exporting, recording, buffer ready
    C->>S: snapshot(duration)
    S-->>C: FrameSnapshot (starts on a keyframe)
    C->>M: willExport (notification, icon flash)
    C->>E: export(snapshot, directory)
    E->>J: run() on export queue
    loop each frame
        J->>J: decode HEVC, append to AVAssetWriter
        J-->>E: progress
    end
    J-->>E: ExportResult or error
    E-->>C: result
    C-->>M: Result<ExportResult, Failure>
    M->>U: notification + reveal in Finder, or alert
```

Recording continues during an export; the snapshot is an immutable copy. An export
fails (and leaves no file) if it is cancelled, if the writer fails, or if no frame
could be written. Each frame is decoded with its own format description, so a
snapshot that spans an encoder reconfiguration still exports.

## Threading

| Context | What runs there |
|---------|-----------------|
| Main actor | All app-layer classes, `RewindSettings`, UI updates. |
| `com.rewind.capture` queue | Frame delivery, timeline rebasing, encode submission. |
| VideoToolbox threads | Encoder output, appends to the store. |
| `com.rewind.export` queue | `ClipExportJob.run` (blocking decode and write). |

`FrameStore`, `FrameEncoder` and `ClipExportJob` guard their state with locks and
are `@unchecked Sendable`. The project builds with strict concurrency checking set
to `complete`.

Termination does synchronous cleanup only (`applicationWillTerminate`). It must not
wait on main-actor work: it runs on the main thread, and main-actor tasks are not
serviced while the app is terminating.

## Settings propagation

Components subscribe to the specific `RewindSettings` publishers they use:

| Setting | Subscriber | Effect |
|---------|-----------|--------|
| `clipDuration` | `AppDelegate`, `MenuBarController` | Resizes the store; updates the menu title. |
| `captureFrameRate`, `selectedDisplayID` | `ScreenRecorder` | Restarts the stream. |
| `captureQuality` | `ScreenRecorder`, `ClipSaver` | Restarts the stream at point (standard) or native pixel (high, maximum) resolution, clearing the buffer when the size changes; sets buffer and export bitrates. |
| `keyboardShortcutEnabled`, `shortcutKeyCode`, `shortcutModifiers` | `KeyboardShortcutManager`, `MenuBarController` | Re-registers the hotkey; updates the menu title. |
| `saveLocation`, `customSavePath` | read by `ClipSaver` at save time | Output directory. |

## Design decisions

- **HEVC in memory, H.264 on disk.** HEVC keeps the rolling buffer small; H.264
  output plays everywhere. The cost is a decode and re-encode at save time.
- **Snapshot-based export.** Copying the frame array under a lock is cheap (frame
  data is reference-counted), and it decouples export from capture entirely.
- **Carbon hotkey.** `RegisterEventHotKey` is the only global hotkey API that needs
  no Accessibility permission.
- **No sandbox.** Required for the global hotkey and unrestricted screen capture.
- **Menu bar only.** `LSUIElement` is true; there is no Dock icon or main window.

## Testing

`make test` (or `swift test`) runs the RewindCore tests. They need no app launch
and no screen recording permission. The pipeline tests push synthetic pixel buffers
through the real encoder, store and export job and read the MP4 back, including a
stream restart mid-buffer and display sizes up to 6016×3384.

`ScreenRecorder`, the UI and the permission flow are not covered by automated
tests; they need a running app with screen recording permission.
