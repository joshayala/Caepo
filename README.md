<p align="center">
  <img src="Assets/AppIcon.svg" width="96" height="96" alt="Caepo logo" />
</p>

<h1 align="center">Caepo</h1>

<p align="center">
  Real-time, system-wide audio transposer for macOS powered by <strong>Rubber Band R3</strong> (<code>Accelerate</code> / <code>vDSP</code>).
</p>

Transpose audio from any app (YouTube, Spotify, QuickTime, etc.)—or target a single running app—without changing playback speed.

## Features

- **System-wide or per-app audio capture** via modern Core Audio Process Taps (`AudioHardwareCreateProcessTap` + `CATapMutedWhenTapped`) — no virtual audio driver required.
- **Rubber Band R3 engine** with stereo linking (`OptionChannelsTogether`), phase locking, transient handling, and native Apple **vDSP** FFT acceleration.
- **Two latency modes** (click-free crossfaded switching):
  - **Video (~60 ms):** `RubberBandLiveShifter` (`OptionWindowShort`) for tighter A/V sync.
  - **Music (~100 ms+):** `RubberBandStretcher` (`OptionEngineFiner` + `OptionWindowStandard`) full multi-resolution R3 processing.
- **Preserve Formants** toggle to keep vocals natural across larger shifts.
- **Headroom + stereo-linked lookahead peak limiter** (`-2.5 dB` pre-DSP trim, matching makeup gain, `-0.3 dBFS` ceiling) to catch phase-realigned peaks transparently.
- **Smooth parameter ramping** (de-zippered pitch, gain, and wet/dry bypass crossfades).
- **Compact SwiftUI window + Menu Bar Extra**, with live output/gain-reduction meters and automatic output device hot-plug handling.

## Requirements

- macOS 15.0+ (macOS 14.2+ Core Audio Process Tap API)
- Xcode Command Line Tools (`xcode-select --install`)

## Download and Install

To install a released build, you don't need to build the app yourself:

1. Go to the [Caepo Releases page](https://github.com/joshayala/Caepo/releases/latest).
2. Download the `.zip` file for your Mac from the latest release.
3. Open the downloaded zip file to extract `Caepo.app`.
4. Move `Caepo.app` to your Applications folder, then open it.

On first activation, allow **System Audio Recording** when macOS asks. You can manage this permission in `System Settings → Privacy & Security → Screen & System Audio Recording`.

## Build & Run

```bash
# Build release binaries and package dist/Caepo.app
chmod +x scripts/build_app.sh
./scripts/build_app.sh

# Launch
open dist/Caepo.app
```

## DSP Benchmark CLI

To measure algorithmic latency, measured impulse delay, CPU usage, and limiter peaks across both modes:

```bash
swift build -c release --product caepo-cli
.build/release/caepo-cli
```

## License

Caepo is licensed under the **GNU General Public License v2.0 or later (GPL-2.0-or-later)** — see [LICENSE](LICENSE). It vendors the [Rubber Band Library](https://breakfastquay.com/rubberband/) (`Vendor/rubberband`).
