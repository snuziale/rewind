<p align="center">
  <img src="docs/images/icon.png" width="128" alt="Rewind icon">
</p>

<h1 align="center">Rewind</h1>

<p align="center">
  A macOS menu bar app that is always recording your screen,<br>
  so you can save the last few seconds <em>after</em> something happens.
</p>

<p align="center">
  <img src="docs/images/settings.png" width="700" alt="Rewind settings window">
</p>

## What it does

Rewind keeps the last 5–60 seconds of your screen in memory. Click the menu bar
icon or press a shortcut and that moment is saved as an MP4.

- **Instant saves** — clips are copied straight from the buffer, with no re-encode
- **Sharp** — records at full Retina resolution
- **Always ready** — recording never pauses while a clip is being saved, and you can save several in a row
- **Light** — hardware HEVC compression keeps the buffer small
- **Out of the way** — lives in the menu bar, no Dock icon

## Install

Requires macOS 12.3 or later.

Install the latest release from a terminal:

```bash
curl -fsSL https://raw.githubusercontent.com/snuziale/rewind/main/scripts/install.sh | bash
```

This downloads the newest disk image, checks its checksum, copies Rewind to
`/Applications` and launches it. Run it again to update.

Or install by hand:

1. Download `Rewind-<version>.dmg` from the [latest release](https://github.com/snuziale/rewind/releases/latest).
2. Open it and drag **Rewind** onto **Applications**.
3. Launch Rewind. The builds are not notarized, so the first time macOS will
   block it: open **System Settings › Privacy & Security** and choose **Open Anyway**.

Or build it yourself (needs Xcode 15 or later):

```bash
git clone https://github.com/snuziale/rewind.git
cd rewind
make install        # builds and copies Rewind.app to /Applications
```

On first launch, allow Rewind under **System Settings › Privacy & Security ›
Screen Recording**. Recording starts as soon as permission is granted.

## Use

| Action | What happens |
|---|---|
| Click the menu bar icon | Saves the last N seconds |
| Press the global shortcut (⇧⌘R by default) | Same, from any app |
| Right-click the menu bar icon | Opens the menu: status, settings, quit |

Clips are saved to the Desktop as `Rewind_YYYY-MM-DD_HH-mm-ss.mp4` and revealed
in Finder.

## Settings

| Setting | Options |
|---|---|
| Clip length | 5–60 seconds |
| Save to | Desktop, Documents, Downloads or any folder |
| Format | **HEVC** (instant, full quality) or **H.264** (plays everywhere, slow to save) |
| Display | Primary display or any connected display |
| Resolution | Standard (half resolution), **High** (full resolution), Maximum (full resolution, double bitrate) |
| Frame rate | 10, 15, 24 or 30 fps |
| Shortcut | Any key combination; function keys work on their own |
| Open at login | Start Rewind when you log in (macOS 13 or later) |

Changing the display, resolution or frame rate restarts the buffer.

## How it works

```
ScreenCaptureKit ─▶ HEVC encoder ─▶ rolling buffer ─▶ MP4
                                    (in memory)       (on save)
```

Frames are compressed as they arrive and kept in a rolling in-memory buffer.
Saving takes a snapshot of that buffer and writes it to disk while recording
carries on. See [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for the details.

## Development

```bash
make build      # release build
make run        # build and launch
make test       # unit tests (no screen recording permission needed)
make icon       # regenerate the app icon
make help       # everything else
```

Or open `Rewind.xcodeproj` in Xcode and press ⌘R.

### Releasing

Push a version tag and GitHub Actions builds a universal app, packages it as a
disk image and publishes it as a release:

```bash
git tag v0.1.0
git push origin v0.1.0
```

`scripts/package-release.sh 0.1.0` builds the same disk image locally, in `build/release/`.

## Troubleshooting

**Recording does not start after rebuilding.** macOS ties screen recording
permission to the exact build. Remove Rewind from the Screen Recording list in
System Settings, then add it again.

**A clip will not play somewhere.** HEVC clips do not play in some older players
and browsers. Switch **Format** to H.264 in Settings.

**The shortcut does nothing.** Another app may already use that combination.
Record a different one under Settings › Shortcut.

**Recording stutters on a 5K display.** Full-resolution capture at 30 fps is at
the limit of the hardware encoder. Lower the frame rate to 24, or set Resolution
to Standard.

## License

[MIT](LICENSE)
