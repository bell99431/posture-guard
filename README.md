# PostureGuard

A **local**, menu-bar macOS posture monitor that watches your sitting position through the built-in front camera and shows short, actionable correction hints in a compact floating capsule near the bottom of the screen — e.g. `Shift torso left a bit · Tilt head right a bit`.

Everything runs **on your Mac**. Video frames stay in memory, are never written to disk, and are never sent to any server. No accounts, no telemetry, no cloud models.

- **Native Swift AppKit shell** — camera authorization, dark-room frame brightening, floating HUD, menu bar, and a live Settings window.
- **Local pose worker** — Python + MediaPipe Pose Landmarker (`lite` model) computes 2D body landmarks.
- **Geometric posture analyzer** — auto-calibration, shoulder-width-normalized metrics, median + EMA smoothing, hysteresis and direction locking so hints do not flicker.
- **Bilingual hints** — Chinese (`zh`) and English (`en`), selectable in Settings.
- **No recompilation for tuning** — all parameters live in `config.json` and apply live from the Settings window.

---

## How it works

```
┌──────────────────────────────────────────────────────────────────────┐
│ PostureGuard.app (Swift / AppKit + AVFoundation + Core Image)         │
│  • Requests camera permission with an explicit NSCameraUsageDescription│
│  • Gamma brightening + contrast boost + proportional resize (640px)    │
│  • Encodes JPEG frames, writes 4-byte big-endian length + bytes to pipe│
│  • Renders floating capsule HUD & menu bar; hosts Settings window      │
└───────────────────────────────┬──────────────────────────────────────┘
                                │ stdin (length-prefixed JPEG)
                                ▼
┌──────────────────────────────────────────────────────────────────────┐
│ worker.py (Python + MediaPipe Pose Landmarker, VIDEO mode)            │
│  • Detects 33 pose landmarks per frame                                │
│  • compute_metrics() -> shoulder/head geometry (posture.py)           │
│  • PostureAnalyzer.update() -> (hint text, state, debug)              │
│  • Writes one JSON line per frame to stdout                           │
└───────────────────────────────┬──────────────────────────────────────┘
                                │ stdout (JSON lines)
                                ▼
                    Capsule HUD (bottom / top)
```

Control commands are exchanged through a tiny `control.txt` file in the app directory:
`calibrate`, `pause`, `resume`, `config`.

### Measurement model

MediaPipe landmarks are converted into **distance-independent** metrics in `posture.py`:

| Metric | Meaning |
| --- | --- |
| `torso_shift` | Shoulder midpoint X divided by shoulder width. Responds directly when you slide your body sideways. |
| `lean_shift` | Horizontal offset between shoulder midpoint and hip midpoint, when hips are visible. |
| `torso_tilt` | Shoulder-line angle (degrees), or shoulder-to-hip angle when hips are visible. |
| `head_shift` | Head center horizontal offset relative to shoulder center, in shoulder-width units. |
| `head_roll` | Ear-line tilt angle (degrees). |
| `head_drop` | Vertical distance from shoulder center to head center, in shoulder-width units. |

Landmark endpoints are **sorted by screen X** before computing angles, avoiding 180° errors caused by left/right landmark ordering in mirrored or non-mirrored camera streams.

On startup, the analyzer collects ~35 frames (about 4 seconds) as a **calibration baseline** tailored to your chair, camera angle, and natural posture. Deviations are then normalized by configurable thresholds, passed through a short median filter and EMA, and gated by:

- **Confirm delay** — a deviation must persist before a hint appears.
- **Release delay** — you must return close to baseline before the hint disappears.
- **Direction lock / switch delay** — small opposing jitter cannot flip "left" into "right" every second.

Hints are graded: mild deviations say `Shift torso left a bit`, strong ones (`|deviation| >= 1.8`) say `Torso leaning left — sit up straight`. Up to two hints are shown at once, ordered by severity. When posture is good, the capsule hides automatically (configurable).

### Camera direction (`invert_direction`)

`AVCaptureConnection.isVideoMirrored` is `false` for raw front-camera data on macOS: the camera sees you face-to-face, so **larger image X corresponds to your body's left**. `invert_direction: true` (the default) accounts for this so correction wording matches your own left/right. If your setup behaves the other way around, toggle it in Settings.

---

## Requirements

- macOS 13 or later, Apple Silicon (`arm64`) — the build target is `arm64-apple-macos13.0`
- Xcode Command Line Tools (`xcode-select --install`)
- Python 3.10+ with `venv`
- Internet access **once** during setup (to install Python packages and download the ~5 MB MediaPipe model)

---

## Install & build

```bash
git clone https://github.com/bell99431/posture-guard.git
cd posture-guard
./build.sh
./start.sh
```

`build.sh` creates `.venv/`, installs `requirements.txt`, downloads `pose_landmarker_lite.task` into `models/`, compiles `PostureGuard.swift` into `PostureGuard.app`, and ad-hoc signs the bundle. `start.sh` opens the app through LaunchServices so macOS attributes camera consent to **PostureGuard** rather than to your terminal.

On first launch, macOS asks for front-camera access. Grant it in the prompt or in **System Settings → Privacy & Security → Camera**.

> **Tip for developers:** ad-hoc code signing ties camera consent to the binary hash, so recompiling may trigger the permission prompt again. For rapid iteration, sign with a stable local certificate (e.g. `codesign --force --deep --sign "Your Local Identity" PostureGuard.app`) so consent persists across rebuilds.

---

## Using the app

A `PostureGuard` icon appears in the menu bar:

- **Settings…** (`⌘,`) — open the live parameter window (see below)
- **Recalibrate** (`⌘C`) — sit upright, then select this to reset the baseline (~4 s)
- **Pause / Resume Monitoring** (`⌘P`)
- **Quit** (`⌘Q`)

The capsule is borderless, always-on-top across Spaces, and click-through (`ignoresMouseEvents = true`), so it never steals focus or blocks clicks.

### Settings window

Menu bar → **Settings…** exposes the key parameters grouped into three sections:

- **Hint Capsule** — language (`zh`/`en`), position (`bottom`/`top`), capsule height, bottom/top offset, font size, hide when posture is OK, text color (`black`/`white`), capsule style (`light`/`dark`).
- **Posture Detection** — invert left/right direction; thresholds for torso lateral shift, shoulder tilt, head shift, head roll, head drop; confirm/release/direction-switch delays; smoothing alpha; median window.
- **Camera** — sample rate (fps), gamma power (lower = brighter), frame width.

Buttons: **Save & Apply**, **Reset Defaults**, **Recalibrate**. Saving writes `config.json`, restyles the capsule immediately, and sends `config` to the worker so thresholds update **without restarting calibration**.

See [CONFIGURATION.md](CONFIGURATION.md) for the full parameter reference and tuning advice.

---

## Project layout

```
PostureGuard.swift      Native macOS app: camera, HUD, menu bar, Settings UI
worker.py               Frame pipe -> MediaPipe -> JSON hint lines
posture.py              Metrics + PostureAnalyzer (calibration, smoothing, hysteresis)
i18n.py                 zh / en message catalog
config.json             Live-editable parameters
Info.plist              App bundle metadata + camera usage description
build.sh                One-command setup & build
start.sh                Launch via LaunchServices
tests/test_posture.py   Unit tests for geometry, direction, hysteresis, i18n
```

## Running the tests

```bash
./build.sh                                   # or install requirements into .venv
.venv/bin/python -m unittest discover -s tests -v
```

The test suite uses synthetic landmarks to verify shoulder-angle sign, hip-based lean, visibility filtering, direction inversion, direction-lock stability, recovery, and bilingual messages. CI runs the same command via `.github/workflows/test.yml`.

## Diagnostics

Create an empty `debug_metrics.txt` next to `worker.py` to log per-frame metrics and hints to `/tmp/pg-metrics.log`, and launch with `--log /tmp/pg-debug.log` to log frame dimensions and banner transitions. Remove `debug_metrics.txt` to turn frame logging off.

## Privacy

- Camera frames are used only for in-memory pose estimation; no screenshots, recordings, or uploads.
- No analytics, network calls (after the one-time model download), or user accounts.
- `config.json` and `control.txt` are the only files written at runtime, both in the app directory.

## License

MIT — see [LICENSE](LICENSE).
