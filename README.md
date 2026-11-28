# lossless-fft-check

**A fast, zero-dependency macOS CLI using Apple Accelerate (`vDSP`) 16K Blackman-Harris FFT to audit lossless audio files (FLAC, WAV, AIFF, ALAC) for lossy transcodes — right in your terminal.**

[![License: MIT](https://img.shields.io/badge/License-MIT-35c48c?style=flat-square)](LICENSE)
[![macOS 13+](https://img.shields.io/badge/macOS-13.0%2B_(Universal)-1f2428?style=flat-square&logo=apple&logoColor=white)](https://github.com/kewellxing/lossless-fft-check/releases/latest)
[![Swift 5.9](https://img.shields.io/badge/Swift-5.9-F05138?style=flat-square&logo=swift&logoColor=white)](Package.swift)

---

## Why?

Downloaded or archived a `FLAC` / `WAV` / `ALAC` album and want to quickly check whether it was secretly transcoded from a 128–320 kbps MP3?

`lossless-fft-check` decodes the middle 20 seconds of each track via native macOS AudioToolbox and runs repeated **16,384-point 4-term Blackman-Harris FFT** windows via Apple Accelerate (`vDSP`), giving you:

- **Conservative 3-tier verdict:** `CLEAN LOSSLESS`, `INCONCLUSIVE` (honestly noting natural acoustic/vintage roll-off), or `SUSPECT LOSSY TRANSCODE`
- **Direct lossy format detection:** Flags inherently lossy containers/codecs (`MP3`, `AAC`, `Opus`, `OGG`) honestly without misleading guesswork
- **Quantitative spectral evidence:** Estimated brickwall cutoff frequency, steepest cliff drop (`dB/kHz`), 19–21.5 kHz residual relative to 8–14 kHz, and **Hi-Res ultrasonic extension (`23–40 kHz`)** for ≥ 88.2 kHz tracks
- **Terminal ASCII high-frequency spectrum graph (`8–22 kHz`)**
- **Single-track or recursive folder batch scanning (`-r`)** with **`--json`** and **`--csv`** export

---

## Example Output (Real Capture)

```text
$ lossless-fft-check clean-lossless-sample.wav suspect-16khz-transcode.wav

[1/2] clean-lossless-sample.wav
    Verdict    : CLEAN LOSSLESS
    Format     : WAV · 44.1 kHz · 16-bit · 2 ch (9 × 16K FFT windows)
    Max Drop   : 2.4 dB/kHz
    19–21.5k   : 0.2 dB (relative to 8–14 kHz)
    Note       : No obvious lossy brickwall cutoff detected (19–21.5 kHz residual 0.2 dB rel ref).
    High-Frequency Spectrum (8–22 kHz, dBFS):
     8.0 kHz | ██████████████░░░░░░░░░░░░░░░░░░ |  -69.6 dB
    12.0 kHz | ███████████████░░░░░░░░░░░░░░░░░ |  -68.7 dB
    16.0 kHz | ██████████████░░░░░░░░░░░░░░░░░░ |  -71.0 dB
    20.0 kHz | ██████████████░░░░░░░░░░░░░░░░░░ |  -71.0 dB
    21.0 kHz | ██████████████░░░░░░░░░░░░░░░░░░ |  -69.6 dB

[2/2] suspect-16khz-transcode.wav
    Verdict    : SUSPECT LOSSY TRANSCODE
    Format     : WAV · 44.1 kHz · 16-bit · 2 ch (9 × 16K FFT windows)
    Est Cutoff : ~16.0 kHz
    Max Drop   : 68.6 dB/kHz
    19–21.5k   : -74.3 dB (relative to 8–14 kHz)
    Note       : Sharp brickwall cutoff around 16.0 kHz (steepest drop 68.6 dB/kHz, 19–21.5 kHz residual -74.3 dB rel ref).
    High-Frequency Spectrum (8–22 kHz, dBFS):
    14.0 kHz | ███████████████░░░░░░░░░░░░░░░░░ |  -68.1 dB
    15.0 kHz | ███████████████░░░░░░░░░░░░░░░░░ |  -68.1 dB
    16.0 kHz | ░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░ | -132.6 dB
    18.0 kHz | ░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░ | -140.1 dB
    20.0 kHz | ░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░ | -142.7 dB

Summary: 2 file(s) — 1 Clean Lossless, 1 Suspect Transcode, 0 Inconclusive, 0 Known Lossy
```

---

## Install

### Option 1: Homebrew (Recommended)

```bash
brew install kewellxing/tap/lossless-fft-check
```

### Option 2: Download Prebuilt Universal Binary (`arm64` + `x86_64`)

Grab `lossless-fft-check-1.0.0-macos-universal.tar.gz` from [Releases](https://github.com/kewellxing/lossless-fft-check/releases/latest):

```bash
tar -xzf lossless-fft-check-1.0.0-macos-universal.tar.gz
chmod +x lossless-fft-check
./lossless-fft-check track.flac
```

### Option 3: Build from Source (Swift 5.9+, macOS 13+)

```bash
git clone https://github.com/kewellxing/lossless-fft-check.git
cd lossless-fft-check
swift build -c release
.build/release/lossless-fft-check track.flac
```

---

## Usage

```bash
# Audit a single lossless track with ASCII spectrum chart
lossless-fft-check track.flac

# Recursively audit an entire album library and export CSV
lossless-fft-check -r ~/Music/Lossless --csv > audit.csv

# Output structured JSON (great for scripts/automation)
lossless-fft-check album/ --json

# Compact output without ASCII chart
lossless-fft-check -r album/ --no-chart
```

---

## Caveats & Engineering Honesty

Spectral inspection is a **heuristic indicator**, not an infallible proof of provenance:
- Old analog tape transfers, solo acoustic piano/cello recordings, or warm mastering can naturally roll off above 16–18 kHz (`INCONCLUSIVE` is used conservatively for gentle roll-offs).
- High-bitrate modern lossy codecs (e.g., 320 kbps AAC / Opus / MP3 V0) may retain energy up to ~19.5–20.5 kHz. Always combine spectral evidence with listening and source provenance.

---

## Related Projects

- **[mac-dac-probe](https://github.com/kewellxing/mac-dac-probe)** — Companion open-source macOS CLI to inspect USB DAC native hardware sample rates, physical integer PCM formats, DoP v1.1 capability, and Core Audio Hog Mode.
- **[HIFI X Player](https://github.com/kewellxing/hifi-x-player)** ([www.hifixplayer.com](https://www.hifixplayer.com/)) — Full visual bit-perfect local Hi-Fi music player for macOS featuring GUI batch 16K FFT album auditing, 2× Retina PNG Audit & Signal Path Share Cards, Core Audio Hog Mode, native APE/FLAC/DSD (DoP v1.1), and 6 skins.

## License

MIT License — see [LICENSE](LICENSE).
