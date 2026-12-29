<p align="center">
  <img src="Resources/AppIcon.iconset/icon_256x256.png" width="100" alt="Jacket">
</p>

<h1 align="center">Jacket</h1>

<p align="center">A native macOS music player for headphone listening</p>

<p align="center">
  <a href="README.md">简体中文</a> · English ·
  <a href="https://github.com/MAXYXAM12/Jacket/releases/latest">Download DMG</a> ·
  <a href="Docs/Listening.md">Listening guide (Chinese)</a>
</p>

Jacket takes its name from the **MacBook headphone jack**. Listen to a stereo recording through headphones with the original left and right channels, place a pair of virtual speakers in front of you, or bring the ambience around you while keeping vocals up front.

Use the built-in headphone jack or an external DAC. Browse local music by album, artist or folder, manage your queue and favorites, follow lyrics and review your listening history.

## Get started

Jacket requires an Apple Silicon Mac running macOS 14.2 or later. The app is ad-hoc signed and has not been notarized by Apple.

1. [Download the DMG](https://github.com/MAXYXAM12/Jacket/releases/latest), open it and drag **Jacket.app** into Applications.
2. Press **⌘O** or drag files and folders from Finder. Manage library locations under Folders → Manage Sources.
3. Check the device and volume under Settings → Output Device. Selecting a device or starting playback may change the system default output.

## Spatial audio

Start with spatial audio off and play a familiar vocal passage. Under Settings → Spatial Audio, choose Virtual Speakers, leave room effects and head tracking off, and apply the changes. Listen for where the voice sits, then try one effect at a time.

| Mode | What to listen for |
| --- | --- |
| Crossfeed | Soften hard panning by mixing a little delayed, low-pass filtered sound from each channel into the opposite ear. |
| Virtual Speakers | Adjust the angle, distance and height of two front speakers to simulate a desktop setup. |
| M/S Three Sources | Place shared content in the center and send the difference signal to the sides. Adjust width by frequency band. |
| Stereo Bed | Render the whole stereo mix as a sound field and hear how its orientation changes as you turn your head. |
| Adaptive Enhancement | Estimate foreground and ambience, then control how much ambience reaches the sides and rear. |

**Primary–Ambient decomposition** (P/A) estimates front sources and ambience from stereo. Audition each path separately. Directional focus adjusts the split. For local playback, NMF / EM refinement and WPE are independent. With the covariance model, NMF / EM and Apple Auto or HRTF HQ, an optional center speaker carries stable centered content. It can include instruments as well as vocals.

**Balanced v1 controls** offer long windows for low-frequency direction estimates and short windows for high-frequency transients. Target covariance adjusts residual stereo correlation. Live input keeps a causal single window.

**Ambient diffusion** offers the original four-direction route as well as adaptive multiband diffusion with bass and onset protection. [Comparison guide (Chinese)](Docs/AdaptiveDiffusion.md)

**Room acoustics** adds reflections to the front sources while keeping extracted ambience separate. With virtual speakers or P/A, choose Apple Auto or HRTF HQ to use frequency-dependent image sources and a separate Jacket late tail. Choose a stereo tail or an eight-direction FDN and preview decay by frequency. Inspect timing and band levels per source, or measure the binaural response offline when the system mixer is available. PHASE uses its own room. [Listening presets](Experiments/013c/Presets) · [Comparison guide in Chinese](Docs/DirectionalRoom.md)

**Binaural rendering** turns virtual sources into left and right ear signals. Choose Apple Auto or HRTF HQ. Virtual Speakers and Adaptive Enhancement also support PHASE, which uses the system default output and forces two point sources for extracted ambience.

**Head tracking** uses a camera or motion sensors in compatible headphones. For camera tracking, face the screen and calibrate. Turn your head slowly and check whether the front speakers seem to stay in place. Calibrate yaw direction per tracking source and optionally enable short-term yaw prediction.

### Settings and measurements

Search settings by keyword. In Adaptive mode, **P/A** estimates foreground and ambience, **Soundstage** places the front sources, and **Ambience** controls the master send, Mid/Side sends and diffusion. A zero master send bypasses P/A. Setting both Mid and Side sends to zero keeps decomposition active.

Open **Settings → Spatial Probe** to measure the digital binaural output offline. Save a reference, change yaw, distance or backend, then compare ear delays, level differences, correlation and frequency response. Direction scans can be exported and reopened as JSON. Room candidates require explicit review and application. Measurements exclude headphone response and perceived location. [Probe guide in Chinese](Docs/Spatial-Probe.md)

[Listening guide and measurements (Chinese)](Docs/Spatial14.md) · [M0–M7 presets](Experiments/014/Presets)

### Comparing spatial models

Under Adaptive → P/A, choose **Balanced v1** for everyday listening, **Wiener P2** for stronger ambience extraction, or **APES** for direction and phase cues. P2 and APES are experimental. Older presets retain PCA, robust Wiener and the five-class posterior model. External inputs keep a separate causal path.

Refinement and instrument guidance are independent of model selection. On macOS 27 with a compatible build, Music Understanding adjusts ambience sends from vocal, drum and bass activity curves. Playback falls back to DSP if analysis fails. Compare the same passage at matched loudness. [Model comparison and reproduction](Docs/PA-Comparison.md) · [Spatial experiments](Docs/Spatial-016.md)

### Signal path

```mermaid
flowchart TD
    A["Decode and optional SRC"] --> B{"Mode"}
    B -->|Off| C["Stereo"]
    B -->|Crossfeed| D["Crossfeed"]
    B -->|Speakers or M/S| E["Front sources"]
    B -->|Bed| H["Binaural renderer"]
    B -->|Adaptive| F["P/A and optional refinement"]
    F -->|Primary| E
    F -->|Recorded ambience| G["Ambience sends"]
    E --> H
    E --> I["Optional reflections and late field"]
    I --> H
    G --> H
    H --> J["Headphones or DAC"]
    C --> J
    D --> J
```

**Five front sources** use a continuous pan estimate to share foreground sound across the centre, half angles and outer pair. This option replaces L/C/R in the adaptive covariance model for local playback and export. It does not recover discrete multichannel stems. Live input and PHASE keep their existing layouts.

**Calibrated rooms** can link early and late sends. The binaural impulse probe displays an energy-time curve, interaural correlation by band and relative direct, early and late energies.

Compare confidence protection, send-domain covariance and late-field masking independently. Diagnostics use synthetic signals and can export a JSON report. [Listening matrix](Experiments/015/README.md) · [Measurement scope](Docs/Validation.md)

Dry, fixed-pose stereo speakers can use [custom HRIR, BRIR and headphone compensation](Docs/SOFA-HRIR-Reference.md) at matching sample rates, with tracking and artificial room disabled, on local tracks up to ten minutes. Optional linked PCM limiting uses the configured peak target. Whole-track peak protection and downward loudness adjustment enforce the peak ceiling only on rendered PCM, avoiding redundant dry peak cuts. A measured BRIR supplies its own room.

### Signal-path inspection

Playback Diagnostics shows the prepared and connected stages, including decode format, actual SRC, static gain, component analysis, source allocation, room, binaural renderer, device and scheduling. Expand the effective parameters, sampled PCM RMS/peaks and preparation timeline, or copy the diagnostic JSON. The spatial geometry, M/S bands, room decay and synthetic measurements complement these records. Apple’s internal HRTF and the DAC analog output are not directly observed.

[Settings mind map](Docs/Jacket-Settings-Mindmap.html) · [Settings-to-processing audit](Docs/PipelineAudit.md) · [Documentation index](Docs/README.md)

## Export and audition

Export a local track as stereo Float32 WAV. The full mix is the default. When soloing, you can explicitly choose that stem. Export follows the effective windowed or whole-track playback plan and uses a fixed orientation, including manual yaw. Dynamic tracking and listening volume are excluded. PHASE is playback only.

Direct audition replaces the current queue and bypasses spatial processing for the exported file. Disable extra spatial processing in other players too. Jacket reads back and verifies the rendered PCM before saving. This check ends before the system volume and physical output.

## External input

Under Settings → External Input, select an active audio process such as IINA and a physical output. The native process tap silences the selected process’s direct output during capture. Alternatively, route the player to BlackHole 2ch and select it as input. Both paths support live P/A with buffering latency. [Setup and limitations (Chinese)](Docs/ExternalInput.md)

## Listening presets

Apply pending spatial edits, then name and save your settings under Settings → Listening Presets. Presets cover spatial audio, room, tracking, resampling, filtering and level policies. Export individual presets as JSON. Imports require confirmation before use. Device selection, hardware volume, exclusive access and capture sources stay local.

## Upsampling and output

Under Settings → Upsampling & Filters, choose Jacket FIR or a system sample rate converter. At 2×, 44.1 kHz sources play at 88.2 kHz and 48 kHz sources at 96 kHz. Available ratios depend on the filter and output device.

With Jacket FIR, adjust the passband, stopband attenuation and phase, then inspect the impulse response and ringing. The lower-left corner of the sidebar shows the source format and device sample rate separately.

[Filter measurements](Docs/SRC.md) · [Performance and validation](Docs/Validation.md) · [P/A model](Docs/PrimaryAmbientModel.md)

## Permissions and privacy

Jacket processes camera frames locally in memory without saving or uploading them. Web playback uses the macOS system output; web DSP is suspended until its process scope can be isolated reliably. The optional download environment mounts a dedicated session folder. You may need to sign in again. Older containers and data are left intact. Read the [privacy policy](PRIVACY.md) and [security notes](SECURITY.md) before enabling it.

## Build from source

On an Apple Silicon Mac with the Swift toolchain installed, run the following command from the repository root. It builds the app, runs offline checks and writes the verified disk image to `dist/`.

```zsh
zsh Scripts/package.sh --dmg
```

[Report an issue](https://github.com/MAXYXAM12/Jacket/issues) · [Contributing](CONTRIBUTING.md) · [GPL-3.0-or-later](LICENSE) · [Name and icon](TRADEMARK.md)
