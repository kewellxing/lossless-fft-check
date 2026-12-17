# lossless-fft-check

**A fast, zero-dependency Apple Silicon & Intel macOS CLI (Spek alternative) using Apple Accelerate (`vDSP`) 16K Blackman-Harris FFT to catch fake lossless FLACs, upsampled Hi-Res files, and zero-padded 24-bit containers — with 2× Retina PNG spectrogram export.**

[![CI](https://github.com/kewellxing/lossless-fft-check/actions/workflows/ci.yml/badge.svg)](https://github.com/kewellxing/lossless-fft-check/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-35c48c?style=flat-square)](LICENSE)
[![Release v2.0.0](https://img.shields.io/badge/Release-v2.0.0_Universal-d4a259?style=flat-square)](https://github.com/kewellxing/lossless-fft-check/releases/latest)
[![macOS 13+](https://img.shields.io/badge/macOS-13.0%2B_(Universal)-1f2428?style=flat-square&logo=apple&logoColor=white)](https://github.com/kewellxing/lossless-fft-check/releases/latest)
[![Swift 5.9](https://img.shields.io/badge/Swift-5.9-F05138?style=flat-square&logo=swift&logoColor=white)](Package.swift)
[![Web Version](https://img.shields.io/badge/Web_Lab-Try_16K_FFT_Online-68d4e8?style=flat-square)](https://www.hifixplayer.com/studio#inspector)

> **Online Web Version (No Install Required):** Want to check a single FLAC/WAV right in your browser (100% local, zero upload) and export a shareable PNG audit card? Try **[HIFI X Player Web Lab — 16K FFT Inspector](https://www.hifixplayer.com/studio#inspector)**.

---

<p align="center">
  <img src="assets/fake-upsampled-96k-24bit.spectrogram.png" alt="lossless-fft-check 2x Retina Spectrogram — Suspect Upsampled Hi-Res + 16-bit Padded in 24-bit" width="100%">
  <br>
  <sub><strong>One-command 2× Retina PNG Spectrogram (<code>--png</code>)</strong> — Instantly reveals a 22.05 kHz CD brickwall inside a 96 kHz container AND deterministic 16-bit zero-padding inside 24-bit PCM.</sub>
</p>

<details>
<summary><strong>Compare: Clean 44.1 kHz Lossless vs. 16 kHz Brickwall MP3 Transcode</strong></summary>
<br>
<table>
  <tr>
    <td width="50%" align="center">
      <img src="assets/clean-lossless-44k.spectrogram.png" alt="Clean Lossless 44.1 kHz Spectrogram"><br>
      <sub><strong>CLEAN LOSSLESS</strong> — Full-band energy intact to 22 kHz</sub>
    </td>
    <td width="50%" align="center">
      <img src="assets/suspect-16khz-transcode.spectrogram.png" alt="Suspect 16 kHz MP3 Transcode Spectrogram"><br>
      <sub><strong>SUSPECT LOSSY TRANSCODE</strong> — Sharp 60.7 dB/kHz cliff at 16.0 kHz</sub>
    </td>
  </tr>
</table>
</details>

---

## What's New in v2.0.0

- **Fake Hi-Res Detection (`SUSPECT UPSAMPLED HI-RES`)** — catches `96 kHz / 192 kHz` containers that exhibit a sharp CD (`22.05 kHz`) or `48 kHz` (`24 kHz`) brickwall cliff with empty ultrasonic space above `23.5 kHz`.
- **Mathematical 24-Bit Zero-Padding Audit** — inspects raw `Int32` PCM samples to prove whether a `24-bit` FLAC/WAV/ALAC uses genuine >16-bit precision or is simply **16-bit audio zero-padded inside a 24-bit container** (`100%` deterministic, zero guesswork).
- **2× Retina Spek-Style PNG Spectrogram Export (`--png`)** — zero-dependency Apple CoreGraphics renderer outputting `1600×960` studio spectrograms with Inferno heatmap, `16 kHz` & `22.05 kHz (CD)` reference lines, aligned side **AVG FFT** curve, and verdict badge.
- **3-Segment Smart Sampling & Silence Skipping** — samples 25% / 50% / 75% across each track and automatically skips near-silent FFT windows (`< -65 dBFS RMS`) so quiet intros/bridges never trigger false `INCONCLUSIVE` verdicts.
- **Multi-Core Apple Silicon Batch Scanning** — scans large folders concurrently across all CPU cores (`-j`), plus `--only-suspect`, `--fail-on-suspect` (exit code `2` for scripts/NAS automation), and auto-TTY ANSI colors.
- **Fixed `-v` / `--version`** (now cleanly prints version and exits `0`).

---

## Why?

Downloaded or archived a `FLAC` / `WAV` / `ALAC` album and want to verify whether it was secretly transcoded from a 128–320 kbps MP3, upsampled from a 44.1 kHz CD to fake "96 kHz / 24-bit Hi-Res", or zero-padded from 16-bit?

Read the full illustrated visual breakdown in our **[Fake FLAC & Upsampled Hi-Res Spectral Guide](https://www.hifixplayer.com/fake-flac-guide)**, or run `lossless-fft-check` directly in your terminal.

---

## Example Output (Real v2.0.0 Capture)

```text
$ lossless-fft-check album/ --png ./spectrograms/ --fail-on-suspect

[1/3] clean-lossless-44k.wav
    Verdict    : CLEAN LOSSLESS
    Format     : WAV · 44.1 kHz · 16-bit · 2 ch (15 × 16K FFT windows)
    Max Drop   : 3.0 dB/kHz
    19–21.5k   : -1.3 dB (relative to 8–14 kHz)
    Note       : No obvious lossy brickwall cutoff detected (19–21.5 kHz residual -1.3 dB rel ref).
    PNG Export : ./spectrograms/clean-lossless-44k.spectrogram.png

[2/3] fake-upsampled-96k-24bit.wav
    Verdict    : SUSPECT UPSAMPLED HI-RES
    Format     : WAV · 96.0 kHz · 24-bit · 2 ch (28 × 16K FFT windows)
    Bit Depth  : 16-BIT PADDED IN 24-BIT — 16-bit audio zero-padded inside 24-bit container (100.00% of 237671 samples have zero lower 8 bits).
    Est Cutoff : ~21.5 kHz
    Max Drop   : 54.0 dB/kHz
    Hi-Res>23k : -70.4 dB (23.5–40 kHz rel ref, CD-wall drop 69.0 dB)
    Note       : CD-band audio is intact, but a sharp 69.0 dB brickwall at ~21.5 kHz leaves 23.5–40 kHz empty (-70.4 dB rel ref) — likely upsampled from 44.1/48 kHz.
    PNG Export : ./spectrograms/fake-upsampled-96k-24bit.spectrogram.png

[3/3] suspect-16khz-transcode.wav
    Verdict    : SUSPECT LOSSY TRANSCODE
    Format     : WAV · 44.1 kHz · 16-bit · 2 ch (15 × 16K FFT windows)
    Est Cutoff : ~16.0 kHz
    Max Drop   : 60.7 dB/kHz
    19–21.5k   : -69.8 dB (relative to 8–14 kHz)
    Note       : Sharp brickwall cutoff around 16.0 kHz (steepest drop 60.7 dB/kHz, 19–21.5 kHz residual -69.8 dB rel ref).
    PNG Export : ./spectrograms/suspect-16khz-transcode.spectrogram.png

Summary: 3 file(s) — 1 Clean, 1 Suspect Transcode, 1 Upsampled Hi-Res, 1 Padded 24-bit, 0 Inconclusive, 0 Known Lossy
```

---

## Install

### Option 1: Homebrew (Recommended)

```bash
brew install kewellxing/tap/lossless-fft-check
# Already installed v1.0.0? Upgrade with:
brew update && brew upgrade kewellxing/tap/lossless-fft-check
```

### Option 2: Download Prebuilt Universal Binary (`arm64` + `x86_64`)

Grab `lossless-fft-check-2.0.0-macos-universal.tar.gz` from [Releases](https://github.com/kewellxing/lossless-fft-check/releases/latest):

```bash
tar -xzf lossless-fft-check-2.0.0-macos-universal.tar.gz
chmod +x lossless-fft-check
./lossless-fft-check track.flac --png spectrogram.png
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
# Audit a single lossless track with colored ASCII spectrum chart
lossless-fft-check track.flac

# Export a 2x Retina Spek-style spectrogram PNG
lossless-fft-check track.flac --png spectrogram.png

# Recursively audit an entire Hi-Res library across all CPU cores, showing only flagged files
lossless-fft-check -r ~/Music/HiRes --only-suspect --fail-on-suspect

# Batch-export spectrograms for flagged tracks only + save CSV report
lossless-fft-check -r ~/Music/Albums --only-suspect --png ./flagged-specs/ --csv > audit.csv

# Output structured JSON (great for scripts/automation)
lossless-fft-check album/ --json
```

---

## Caveats & Engineering Honesty

Spectral inspection is a **heuristic indicator**, while 24-bit zero-padding detection is a **deterministic bit-level check**:
- Old analog tape transfers, solo acoustic piano/cello recordings, or warm mastering can naturally roll off above 16–18 kHz (`INCONCLUSIVE` is used conservatively for gentle roll-offs).
- High-bitrate modern lossy codecs (e.g., 320 kbps AAC / Opus / MP3 V0) may retain energy up to ~19.5–20.5 kHz. Always combine spectral evidence with listening and source provenance.

---

## Related Projects & Guides

- **[Fake FLAC & Upsampled Hi-Res Spectral Guide](https://www.hifixplayer.com/fake-flac-guide)** — Illustrated guide to reading spectrograms and spotting fake lossless / fake Hi-Res releases.
- **[HIFI X Player](https://github.com/kewellxing/hifi-x-player)** ([www.hifixplayer.com](https://www.hifixplayer.com/)) — Full visual bit-perfect local Hi-Fi music player for macOS featuring GUI batch 16K FFT album auditing, 2× Retina PNG Audit & Signal Path Share Cards, Core Audio Exclusive (Hog Mode), native APE/FLAC/DSD (DoP v1.1), and 6 skins.

## License

MIT License — see [LICENSE](LICENSE).
