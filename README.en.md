<p align="center">
  <img src="Resources/AppIcon.iconset/icon_256x256.png" width="100" alt="Jacket app icon">
</p>

<h1 align="center">Jacket</h1>

<p align="center"><strong>A native Hi-Fi music player and open audio DSP experimentation platform for headphone listening on Mac</strong></p>

<p align="center">
  <a href="README.md">简体中文</a> · English
  &nbsp;|&nbsp; <a href="https://github.com/MAXYXAM12/Jacket/releases">Releases</a>
  &nbsp;|&nbsp; <a href="https://github.com/MAXYXAM12/Jacket/issues">Issues</a>
</p>

**Released version 0.11.0 · build 50** · Apple Silicon · macOS 14.2+

[Download DMG](https://github.com/MAXYXAM12/Jacket/releases/download/v0.11.0/Jacket-0.11.0.dmg) · [Release notes and SHA-256](https://github.com/MAXYXAM12/Jacket/releases/tag/v0.11.0) · [Listening guide in Chinese](Docs/Listening.md) · [Benchmarks](Docs/Performance.md)

## From the MacBook headphone jack

Jacket takes its name from the **MacBook headphone jack**. Play a stereo recording through headphones, place two virtual speakers in front of you, or send part of the recording’s ambience to the sides and rear. You can compare each change against the original stereo mix.

Browse a local library by album or artist, manage a queue, follow lyrics and review listening history. Choose the built-in headphone output or an external DAC and inspect engine rate, hardware format and exclusive access. Actual output capabilities depend on the device. Exclusive access alone cannot guarantee bit-perfect playback.

## Changes in 0.11.0

A gold 3.5 mm plug and pale blue sound waves on frosted glass connect the new icon to the MacBook headphone jack. The Dock, sidebar and About panel share the same artwork.

- **Browse albums.** Covers align at the top, with the artist directly below each title. Open the album for its track count and duration. Settings now matches the other sidebar rows, and Add Music takes up less space.
- **Go to an artist.** Hover over an artist on an album card, in an album header or in a track row on the album page. The name becomes underlined and the pointer changes to a hand. Click to open the artist, then press Esc or use the back arrow to return.
- **Check the output.** The sidebar shows exclusive access, device rate, device name, source format and processing mode for local playback. A warning appears if the engine and device rates differ. Hover for rendering details and preparation time.

## Changes in 0.10.1

Press **⌘O** or drag files and folders from Finder into the window. Manage sources from the Folders page. Folders refresh every minute. Individually added files remain indexed independently. Incomplete scans retain existing entries. Removing the last source clears the corresponding favorites and listening history while leaving files on disk.

Under **Settings → Upsampling**, opt into 96 kHz per device. The default still follows the source clock family. This release also adds a linear-phase Apodizing filter, HAL clock checks and an [analysis of processing order](Docs/SRC.md).

The sidebar now has one Settings button. About shows the installed version and build. It contacts GitHub for the latest stable release only when you check for updates. The loading indicator sits beside the preparation status. The play button still toggles autoplay while the track loads.

**Camera tracking** estimates yaw from the nose relative to the eyes and falls back to Vision angles. Calibration now includes roll. Face the screen and calibrate with translation off for a first comparison.

**Adaptive Enhancement** now keeps more centered, in-phase content in the front pair. Turn off center stabilization in the decomposition panel for comparison. Four-way diffusion matches delays across each mirrored pair while retaining different delays between angles.

## Getting started

1. Open the DMG and drag **Jacket.app** into Applications. This arm64 build is ad-hoc signed and has no Developer ID signature or Apple notarization. It keeps your existing library and preferences.
2. Import a local file. Check the device, level and rate under Output & Performance. Playback or device selection can change the system default output. Start with spatial processing off for a stereo reference.
3. For a desktop speaker setup, select Virtual Speakers and start with room effects and tracking off. For a stable front image with more ambience, choose Adaptive Enhancement and start with basic separation.
4. Change one parameter at a time and apply the edits. Output & Performance shows first PCM readiness and full preparation time. Actual sound starts after device and renderer startup.

## Signal architecture

The diagram shows the optional paths for local files. Speaker geometry determines placement. Primary–Ambient decomposition estimates components, M/S controls common and difference signals, and binaural rendering maps the scene to headphones.

```mermaid
flowchart TD
    A["Local file"] --> B["Decode and optional SRC"]
    A -.-> C["Apple instrument activity"]
    B --> D{"Playback mode"}
    D --> E["Stereo or crossfeed"]
    D --> F["Virtual pair, M/S or bed"]
    D --> G["Adaptive P/A"]
    G --> H["Optional NMF and WPE"]
    H --> I["M/S ambience sends"]
    C -.-> I
    I --> J["Front and ambient sources"]
    J --> K["Optional room and reflections"]
    F --> K
    K --> L["Apple binaural rendering"]
    T["Vision or headphone pose"] -.-> L
    L --> O["Headphones"]
    E --> O
```

### Five spatial modes

| Mode | Signal path | Listen for |
|---|---|---|
| Crossfeed | Mix a delayed, low-pass copy of each channel into the opposite ear without HRTF | Hard-panned instruments |
| Virtual Speakers | Two front sources with adjustable angle, distance and height | Placement and room cues |
| M/S Three Sources | Mid in front, Side distributed to the left and right | Frequency-dependent width and center focus |
| Stereo Bed | Render the stereo recording as an ambient bed | Orientation with head movement |
| Adaptive Enhancement | Estimate primary and ambient components, keeping unsent material at the front | Front clarity and envelopment |

Adaptive playback offers a covariance model, robust Wiener processing and classic PCA. The covariance model supports an optional low-rank spectral prior (NMF) and delayed prediction (WPE). Ambience can feed a stereo bed, two rear sources, a quad bed or four diffused channels. Complementarity is testable before rendering. Stereo observations cannot uniquely recover the original room or individual sources. Jacket does not decode Dolby Atmos objects.

Room options vary by mode and include early reflections, late reverb, Apple Reverb and image sources. Apple Auto and HRTF HQ use AVAudioEnvironmentNode. PHASE is available for Virtual Speakers and Adaptive Enhancement, using the system default output and full-track scheduling. Camera-based Vision and compatible Core Motion headphones provide tracking options. Personalized spatial audio and automatic system head pose require special entitlements absent from this ad-hoc build.

### Windowed streaming analysis (experimental, off by default)

Under Spatial Audio → Adaptive Enhancement → Separation, select the covariance model, use a nonzero blend and choose Auto or HRTF HQ. When static peak protection and loudness normalization are both off, enable **流式分块分析（实验）** and apply. Keep global analysis if you need either gain policy.

| Schedule | When playback starts | Trade-off |
|---|---|---|
| Global analysis | After full decode and global statistics, optionally queuing refined sections as they finish | Consistent priors and activity guidance from the start |
| Windowed analysis | After the first overlapping windows are ready, while later sections continue in the background | Local priors affect separation. Late guidance applies only to uncommitted sections |

This setting is for local files. Both paths retain full-length PCM for playback and seeking. Memory scales with duration. Seeking beyond prepared audio waits for data.

On macOS 27 with a compatible build, Music Understanding runs in a helper process. Vocal, drum and bass activity curves adjust ambience sends without producing isolated stems. Analysis failures fall back to DSP. The session caches up to 12 successful analyses.

## Upsampling and levels

Choose a converter under **Settings → Upsampling → Local converter**. This selection applies to local stereo and spatial playback on the next load. Use the apply button to reload the current track at the same position. For 44.1 or 48 kHz sources, the hardware and filter determine whether 2× or 4× is available. Identical rates bypass conversion.

| Converter | When to use it |
|---|---|
| Jacket FIR | Set bandwidth and rejection targets and inspect impulse response, ringing and group delay |
| Apple Mastering · Max | Preserve more bandwidth near the source Nyquist frequency |
| Apple Mastering · High | Use the High quality setting of the same algorithm for a slightly wider transition and shorter low-level ringing |
| Apple Normal · Max | Shorten ringing at the cost of earlier high-frequency roll-off on 44.1 kHz sources |
| Apple Minimum Phase · Max | Reduce pre-ringing while accepting longer post-ringing and frequency-dependent group delay |

**Jacket FIR** defaults to linear-phase Kaiser at 18 kHz. Choose a 20 kHz passband to retain more treble. Equiripple uses weighted least squares to control passband and stopband errors. Gaussian uses a Gaussian window. Halfband preserves the original samples and computes only the intermediate samples, with a transition that crosses the input Nyquist frequency. Linear and cubic interpolation are available for comparison.

Linear-phase Kaiser, Gaussian and Apodizing support 4×. Equiripple, Halfband, mixed phase and minimum phase are limited to 2×. Halfband requires linear phase. See the [measurements and test commands](Docs/SRC.md) for ringing, overshoot and imaging results.

**Levels** include waveform, loudness and peak estimates, static gain control and optional output limiting. A pre-render estimate cannot guarantee a true-peak ceiling after binaural processing.

The following timings are from v0.10.0. In a three-minute synthetic test on M4 Pro with refinement and instrument guidance enabled, native-rate first PCM was ready in 6.97 s globally and 0.91 s with windowed analysis. Windowed 2× preparation delivered the first audio in 1.85 s with Jacket and 2.06 s with Apple. See [measurements and methodology](Docs/Performance.md).

## Build and verify

Use an Apple Silicon Mac with Swift. This release was built with the macOS 27 SDK. Older SDKs may omit instrument analysis.

```zsh
zsh Scripts/package.sh --dmg
zsh Scripts/bench.sh
```

The first command builds the app and analysis helper, runs offline checks, signs the bundle and verifies the image in `dist/`. The second runs offline benchmarks. Running JacketChecks without flags or invoking live diagnostics can change the output device, sample rate or hardware volume. Only run those separately in a suitable hardware environment.

## Permissions, privacy, and external components

Jacket requests access to files and the music library, camera, motion data, and system-audio capture according to the functions in use. Camera frames and captured raw audio are processed in local memory and are not saved or uploaded by Jacket. See [PRIVACY.md](PRIVACY.md) for details.

### Optional Apple Music download environment

Local playback and core DSP do not require these tools. The optional Apple Music download functionality separately installs or invokes Homebrew, Go, GPAC, Apple `container`, a wrapper, and apple-music-downloader. These external components **are not bundled in this repository**.

The current implementation has the following security boundaries:

- apple-music-downloader is fetched from its upstream default branch without pinning a commit;
- the wrapper image reference is configurable and the default is not pinned to an image digest;
- the user's home directory is mounted into the container for compatibility with the login and session-file layout;
- the user can opt to store an Apple ID password in the macOS Keychain; two-factor authentication codes are passed through temporary files with permissions set to `0600`.

This feature should therefore not be considered fully isolated from the host. Review upstream code and image sources before use, together with [SECURITY.md](SECURITY.md) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## Contributing and licensing

Feedback, reproducible DSP tests, documentation improvements, and code contributions are welcome through [Issues](https://github.com/MAXYXAM12/Jacket/issues). Please read [CONTRIBUTING.md](CONTRIBUTING.md) (including DCO sign-off requirements) before contributing. Report security issues privately according to [SECURITY.md](SECURITY.md).

- Copyright © 2026 MAXYXAM12.
- Jacket is licensed under the [GNU General Public License v3.0 or later](LICENSE) (`GPL-3.0-or-later`). The license does not transfer authors' copyright; distributed derivative works must comply with the applicable corresponding source, license, and notice requirements.
- Early Gaussian and Blackman–Harris filter parameters and the apodizing roll-off design drew on [RLPlayer-Mac](https://github.com/BH2VOQ/RLPlayer-Mac). Jacket computes FIR coefficients locally. AVAudioConverter provides the Apple options. See [NOTICE](NOTICE) and [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for attribution and provenance.
- Use of the Jacket name and icon is described in [TRADEMARK.md](TRADEMARK.md). Jacket is not affiliated with or officially endorsed by Apple, HQPlayer, Roon, or RLPlayer.
