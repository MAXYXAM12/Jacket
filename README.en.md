<p align="center">
  <img src="Resources/AppIcon.iconset/icon_128x128.png" width="100" alt="Jacket app icon">
</p>

<h1 align="center">Jacket</h1>

<p align="center"><strong>A native Hi-Fi music player and open audio DSP experimentation platform for headphone listening on Mac</strong></p>

<p align="center">
  <a href="README.md">简体中文</a> · English
  &nbsp;|&nbsp; <a href="https://github.com/MAXYXAM12/Jacket/releases">Releases</a>
  &nbsp;|&nbsp; <a href="https://github.com/MAXYXAM12/Jacket/issues">Issues</a>
</p>

**Current version: 0.9.7 Demo (build 42)** · Apple Silicon · macOS 14.2+

[Download Jacket 0.9.7 DMG](https://github.com/MAXYXAM12/Jacket/releases/download/v0.9.7/Jacket-0.9.7-Demo.dmg) · [Release notes and SHA-256 checksum](https://github.com/MAXYXAM12/Jacket/releases/tag/v0.9.7)

## 1. About Jacket

The name Jacket comes from the **MacBook headphone jack**. The project began with an interest in using the MacBook's own audio hardware and Apple Silicon's computing power to explore music playback, digital signal processing, and spatial hearing over headphones.

Jacket aims to give listeners not only a way to play music, but also the ability to understand, configure, and verify what happens to the signal along the way: from sample-rate conversion and digital filter design to gain management, peak analysis, and binaural spatial enhancement of conventional stereo recordings.

The project has three core directions:

| Direction | Design goal |
| --- | --- |
| **Digital audio processing** | Configurable FIR upsampling, an explicit numerical signal path, and inspectable filter responses |
| **Headphone spatial audio** | Stereo-to-binaural enhancement using spatial cues, room acoustics, and head tracking |
| **Native music playback** | A macOS-native interface, local music management, and Core Audio output control |

Processing is not intended to be mandatory for all music. Upsampling, spatial enhancement, and gain management can be configured as needed, allowing listeners to compare conventional stereo playback with different DSP approaches.

## 2. Audio DSP and upsampling

### 2.1 Sample-rate conversion and numerical signal path

Jacket aims to preserve the source sample-rate family. Common upsampling paths are **44.1 → 88.2 / 176.4 kHz** and **48 → 96 / 192 kHz**; halfband, equiripple, and phase shaping are limited to 2× in the current implementation, and the UI enforces this; tracks at other sample rates can retain their native rate rather than being forced to 96 kHz.

The regular local DSP path uses block-based Float64 processing and FIR accumulation, followed by peak analysis, optional static gain, and conversion to Float32 for the macOS audio engine. A direct Float32 playback path is also available when no DSP is required and its conditions are met. Float64 is an internal computational precision, not a claim about the effective resolution of the DAC or the entire physical audio system.

### 2.2 Customizable FIR filters

Jacket provides polyphase sinc FIR, halfband filters, parametric designs, and fixed presets, including Gaussian / Kaiser / Blackman–Harris windows and Parks–McClellan equiripple design, with apodizing variants. Short linear and cubic interpolation kernels are also available for comparison.

Depending on the selected design method, users can configure:

- Passband edge and transition band;
- Target stopband attenuation and passband ripple;
- Filter design method and linear, minimum, or mixed phase (some structures require linear phase).

**A design target is not the same as achieved performance.** Jacket displays frequency response, passband deviation, stopband response, group delay, and impulse response based on the generated filter coefficients. Numerical equivalence checks compare block-based and whole-track reference processing.

### 2.3 Dynamic range and peak analysis

- Sample peak, FIR-based true-peak estimation, RMS, LUFS, crest factor, and waveform analysis.
- Optional attenuation-only loudness normalization and static gain management based on peak estimation, rather than a compressor or limiter inserted by default.
- Optional static headroom management after spatial preparation. This does not provide a strict true-peak ceiling at the final dynamic HRTF output.

## 3. Spatial audio: Stereo-to-Binaural Enhancement

Jacket's spatial audio is primarily designed for ordinary two-channel PCM music and headphones. It explores more natural binaural presentation by preserving and restructuring stereo spatial cues, without assuming that the original mix contains separate audio objects. It is not a Dolby Atmos decoder and does not claim to uniquely reconstruct the original three-dimensional sound field from stereo.

### 3.1 Spatial rendering modes

| Mode | Approach |
| --- | --- |
| **Standalone Crossfeed** | Low-pass, fractional-delay cross-channel mixing with center-image gain compensation to reduce total channel isolation on headphones; no HRTF or additional room processing. |
| **Virtual Speakers** | Two virtual L/R HRTF point sources; room off for Monitor, room on for Room. No cascaded Crossfeed. |
| **Three-source M/S** | Splits stereo into Mid and Side components, mapped to center and lateral sources, with four-band Side gain control. |
| **Stereo Ambience Bed** | Renders the original stereo signal as an ambience bed that responds to changes in head orientation. |
| **Adaptive Enhancement (experimental)** | Time-frequency Primary–Ambient analysis estimates primary and residual components, rendering them through frontal point sources and an ambience bed respectively. |

Legacy Natural Speaker is retained only for existing configurations. Old Monitor settings migrate to Virtual Speakers with room disabled. The settings now show only relevant controls; offline preparation requires explicit Apply, while geometry and pose controls remain live when no unapplied edits are pending. New configurations use a fixed frontal listener instead of automatically enabling the camera.

### 3.2 Adjustable spatial cues and room acoustics

- **Frequency-dependent M/S control:** selectable bass mono processing, crossover frequencies, four Side-band gains, and high-frequency softening to shape width and imaging.
- **Virtual source geometry:** adjustable azimuth, speaker radius, distance, height, and source gain parameters.
- **Early reflections and late reverberation:** room presets, reflection delay and level, late RT60, damping, frequency shaping, and transient protection.

The main binaural rendering backend currently uses Apple's `AVAudioEnvironmentNode`. Spatial preparation still includes whole-track buffering; the complete production path is not yet a fully real-time adaptive streaming spatial processor.

### 3.3 Head tracking

Jacket can dynamically update listener orientation using Vision-based facial pose estimation from a Mac's front-facing camera or motion data from compatible AirPods / headphones. It supports calibration, sensitivity, and pose smoothing. With tracking enabled, the virtual scene can respond to head rotation. Real-world latency and localization accuracy still require hardware validation.

### 3.4 Research and engineering status

The 0.9.7 Demo also includes standalone reference implementations for block-based M/S and room processing, directional HRIR FIR convolution, image-source geometry, diffuse FDN reverberation, and binaural metrics including ITD, ILD, IACC, and DRR. Some are not yet integrated into the actual playback path; no measured HRIR dataset or SOFA importer is bundled.

See the [Spatial Roadmap](Docs/SpatialRoadmap.md) for implementation status, technical limitations, numerical validation, and future milestones. Headphone EQ, personalized HRTF, and multichannel upmixing (P2/P3) are not included in the 0.9.7 Demo.

## 4. Music playback and macOS integration

| Feature | Description |
| --- | --- |
| **Local music library** | Track scanning, metadata and artwork, album and artist views, favorites, listening statistics, lyrics, and playback modes |
| **Core Audio output** | Output device management, sample-rate and physical-format inspection, optional Hog Mode, and hardware volume control, with the MacBook's built-in headphone output as a primary design scenario |
| **Apple Music** | Web sessions, system-audio capture into Jacket's audio-processing chain, and an optional external download environment |
| **Native macOS experience** | Built with Swift / SwiftUI, AVFoundation / AVFAudio, Accelerate, Core Audio, Vision, and Core Motion |

Actual hardware output format, exclusive access, and sample-rate availability depend on the device and system state. Hog Mode alone is not a guarantee of bit-perfect playback.

## 5. Installation and use

### System requirements

- Apple Silicon (arm64) Mac; Intel installers are not distributed.
- macOS 14.2 or later (newer interface features are conditional on OS availability).
- To build from source, use Swift / Xcode Command Line Tools with macOS 26 SDK support (the Swift Package manifest uses tools-version 5.9).

### Download

1. Download the DMG from [GitHub Releases](https://github.com/MAXYXAM12/Jacket/releases).
2. Open the disk image and drag `Jacket.app` into Applications.
3. Try ordinary local music playback first, then explore upsampling, spatial audio, and head tracking.

The current release is a **Demo / Pre-release**. The app uses ad-hoc signing and has not been signed with Apple Developer ID or notarized. macOS may require approval in System Settings → Privacy & Security on first launch. The release page provides a SHA-256 checksum file.

## 6. Building and verification

The core program requires no third-party Swift packages.

```bash
git clone https://github.com/MAXYXAM12/Jacket.git
cd Jacket
swift build
zsh Scripts/run.sh
```

Build the app and DMG:

```bash
zsh Scripts/package.sh
```

The outputs are `dist/Jacket.app` and `dist/Jacket-0.9.7-Demo.dmg`. The packaging script copies the license and third-party notices into the app's `Contents/Resources`.

### DSP regression checks

Checks that do not access the system HRTF component, physical output devices, or hardware volume:

```bash
swift run JacketChecks --spatial-dsp
swift run JacketChecks --dsp-only
```

Full checks and hardware-related diagnostics:

```bash
swift run JacketChecks
swift run JacketChecks --spatial-live
swift run JacketChecks --output
```

Full checks also cover output devices and hardware volume. They may temporarily change device volume, attempt to acquire/release Hog Mode, and adjust sample rates for the test path. Run these only in an environment suitable for real audio-hardware testing; do not automatically run the full checks or hardware diagnostics in ordinary CI. Apple Music environment preparation, login, and shutdown also have external side effects.

**0.9.7 release verification:** the arm64 Release build, both DSP-only regression suites, app signing verification, and DMG checksum verification passed. Real-world verification of DMG mounting, system HRTF, playback hardware, the camera, and motion sensors is still pending.

## 7. Permissions, privacy, and external components

Jacket requests access to files and the music library, camera, motion data, and system-audio capture according to the functions in use. Camera frames and captured raw audio are processed in local memory and are not saved or uploaded by Jacket. See [PRIVACY.md](PRIVACY.md) for details.

### Optional Apple Music download environment

Local playback and core DSP do not require these tools. The optional Apple Music download functionality separately installs or invokes Homebrew, Go, GPAC, Apple `container`, a wrapper, and apple-music-downloader. These external components **are not bundled in this repository**.

The current implementation has the following security boundaries:

- apple-music-downloader is fetched from its upstream default branch without pinning a commit;
- the wrapper image reference is configurable and the default is not pinned to an image digest;
- the user's home directory is mounted into the container for compatibility with the login and session-file layout;
- the user can opt to store an Apple ID password in the macOS Keychain; two-factor authentication codes are passed through temporary files with permissions set to `0600`.

This feature should therefore not be considered fully isolated from the host. Review upstream code and image sources before use, together with [SECURITY.md](SECURITY.md) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## 8. Contributing and licensing

Feedback, reproducible DSP tests, documentation improvements, and code contributions are welcome through [Issues](https://github.com/MAXYXAM12/Jacket/issues). Please read [CONTRIBUTING.md](CONTRIBUTING.md) (including DCO sign-off requirements) before contributing. Report security issues privately according to [SECURITY.md](SECURITY.md).

- Copyright © 2026 MAXYXAM12.
- Jacket is licensed under the [GNU General Public License v3.0 or later](LICENSE) (`GPL-3.0-or-later`). The license does not transfer authors' copyright; distributed derivative works must comply with the applicable corresponding source, license, and notice requirements.
- FIR development references RLPlayer-Mac, which is also licensed under GPL-3.0-or-later. See [NOTICE](NOTICE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for algorithm provenance and third-party rights notices.
- Use of the Jacket name and icon is described in [TRADEMARK.md](TRADEMARK.md). Jacket is not affiliated with or officially endorsed by Apple, HQPlayer, Roon, or RLPlayer.
