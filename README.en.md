<p align="center">
  <img src="Resources/AppIcon.iconset/icon_128x128.png" width="100" alt="Jacket app icon">
</p>

<h1 align="center">Jacket</h1>

<p align="center"><strong>A native macOS music player and open DSP lab for headphone listening</strong></p>

<p align="center">
  <a href="README.md">简体中文</a> · English
  &nbsp;|&nbsp; <a href="https://github.com/MAXYXAM12/Jacket/releases">Releases</a>
  &nbsp;|&nbsp; <a href="https://github.com/MAXYXAM12/Jacket/issues">Issues</a>
</p>

**Current stable release: 0.18.0 (Build 100)** · Apple Silicon · macOS 14.2+

**[Download DMG](https://github.com/MAXYXAM12/Jacket/releases/download/v0.18.0/Jacket-0.18.0.dmg)** · [Release notes and SHA-256](https://github.com/MAXYXAM12/Jacket/releases/tag/v0.18.0) · [Bundled presets](Resources/Presets/README.md)

## 1. About Jacket

The name comes from the **MacBook headphone jack**. Jacket started with a question: how far can a Mac take local playback, filter design, and headphone spatial audio without external hardware?

It brings together a **native music player, configurable upsampling filters, and binaural DSP**. You can play the original stereo signal or enable processing one stage at a time, inspect filter responses, compare spatial settings, and export the result. None of the processing is required for playback.

## 2. Headphone spatial audio

Jacket uses cues already present in ordinary stereo recordings to produce a binaural presentation. It is not a Dolby Atmos decoder and does not claim to reconstruct the original 3D scene from two channels.

| Mode | How it works |
| --- | --- |
| **Virtual speakers** | Renders left and right as two virtual sources. Turn the room off for a dry reference, or add room processing. |
| **Three-way M/S** | Places Mid in front and Side to either side, with per-band Side level control. |
| **Adaptive spatial enhancement (P/A)** | Separates primary and ambient components using Classic PCA, Robust Wiener, Covariance v1, Wiener P2, or APES; routes ambience to a quad bed, four-way diffusion, or discrete side/rear sources. |
| **Crossfeed** | Uses delayed, low-pass crossfeed to reduce hard left/right separation without HRTF. |

- **Coherence-based L/C/R** can send components identified as centered to a separate center source. It is a tool for testing center-image stability, not an automatic correction for intentionally panned sources.
- **Room acoustics** offers Apple Reverb and a configurable Jacket path with frequency-shaped image-source early reflections and an eight-direction FDN tail. RT60 and damping are controls for the Jacket tail, not Apple factory reverb.
- **Binaural rendering** primarily uses Apple **HRTF HQ**, with custom HRIR/BRIR reference support and head tracking via a compatible device or camera. PHASE is an optional experimental backend for local real-time playback; select HRTF HQ explicitly for reproducible offline WAV export. Export re-renders at a fixed head pose rather than recording live playback.
- **Spatial probes** compare direction, imaging, room, and processing settings in the digital domain. They do not measure your headphones or a physical room.

## 3. Audio DSP and playback

```mermaid
flowchart LR
    A["Local stereo PCM"] --> B["Optional SRC / FIR upsampling"]
    B --> C["Optional spatial processing: routing / room / binaural"]
    C --> D["Optional output limiter"]
    D --> E["Core Audio output"]
```

This diagram summarizes the usual HRTF playback path in the stable release. Whole-track headroom and output limiting act at different points; see the [DSP and settings guide](Docs/DSP-Hierarchy-and-Studio.md).

- **Sample-rate families:** common 2× conversions are 44.1 → 88.2 kHz and 48 → 96 kHz, with a different Halfband design for each family. Jacket also offers configurable FIR filters, Apple converters, device-aware strategies, and filter-response and impulse-response views. See [SRC documentation](Docs/SRC.md).
- **Precision:** Jacket uses Float64 for major custom DSP kernels and Float32 for audio buses and the Apple rendering interface. This does not imply end-to-end bit-perfect output.
- **Native playback:** local library, album and artist views, lyrics, Core Audio device selection, and optional Hog Mode. [Live external input](Docs/ExternalInput.md) uses a different path from whole-track offline export.
- **Eight curated presets:** EXT for externalization, FID for fidelity, CTR for center imaging, plus CIN-1 and OUT-1. Start by comparing FID-1 with EXT-1, or see all parameters in the [preset guide](Resources/Presets/README.md).

## 4. Installation and building from source

1. Download the [0.18.0 DMG](https://github.com/MAXYXAM12/Jacket/releases/download/v0.18.0/Jacket-0.18.0.dmg), open it, and drag `Jacket.app` into Applications.
2. When upgrading from an older build or Preview, **export your presets and back up local Jacket data first**, then follow the [stable release notes](https://github.com/MAXYXAM12/Jacket/releases/tag/v0.18.0) for a clean install. Old settings are not guaranteed to be compatible. Do not treat removal of local state as a routine in-place update.
3. The app is ad-hoc signed and not notarized. Download the checksum from the same release page and run `shasum -a 256 -c Jacket-0.18.0.dmg.sha256` alongside the DMG.

> **Output levels:** bundled presets disable whole-track headroom, loudness normalization, and output limiting. If digital headroom is unknown, enable the appropriate protection in Output & Levels. Turning down an analog volume control cannot prevent clipping that has already occurred upstream.

On an Apple Silicon Mac with the Xcode / Swift toolchain installed:

```bash
zsh Scripts/package.sh --dmg
```

The script runs packaging checks and writes artifacts to `dist/`. See [Validation](Docs/Validation.md) and the [release verification report](Docs/Report-kimi.md) for test coverage.

## 5. Documentation, contributing, and license

[DSP and settings](Docs/DSP-Hierarchy-and-Studio.md) · [Spatial probes](Docs/Spatial-Probe.md) · [Listening guide](Docs/Listening.md) · [Custom HRIR / SOFA](Docs/SOFA-HRIR-Reference.md) · [Privacy](PRIVACY.md)

Please report reproducible issues on [GitHub](https://github.com/MAXYXAM12/Jacket/issues). Read the [contribution guide](CONTRIBUTING.md) before submitting code and the [security policy](SECURITY.md) for security reports. Source is licensed under [GPL-3.0-or-later](LICENSE); see [NOTICE](NOTICE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for third-party notices.
