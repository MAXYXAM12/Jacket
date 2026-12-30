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
3. Check the device and volume under Settings → Output & Levels (输出与电平). Selecting a device or starting playback may change the system default output.

## Spatial audio

Start from Settings → Sound Home (声音主页): play "Original Stereo" to check the untouched signal, then audition the one-click targets (Wide Externalization, Fidelity, Immersive). Each target applies a bundled preset in full, including its SRC and linear level settings, while keeping your local head-yaw calibration. Presets leave whole-track peak headroom off and assume ample digital attenuation in Core Audio downstream of Jacket. To tweak manually, open Settings → Spatial Tuning (空间调校), which defaults to the Simple tier, pick Virtual Speakers, leave room effects off, adjust speaker angle and click Apply Changes. Switch to Advanced or Expert for more controls.

There are **4 spatial layouts**:

| Mode | What to listen for |
| --- | --- |
| Crossfeed | Mixes a little low-passed, delayed opposite-channel signal in the electrical signal domain (no HRTF) with center compensation. Softens hard panning rather than externalizing; around −12 dB is a natural starting point. |
| Virtual Speakers | Two front HRTF point sources with adjustable angle, distance and height for a desktop-speaker feel. Room off = Monitor, room on = Room. |
| M/S Three Sources | Places the shared Mid in the center and sends frequency-split Side bands outward. A dedicated **strong-width** option: width comes from added lateral energy, at the cost of ear-spectrum coloration, comb filtering and mono-folddown loss (stated in the UI). |
| Adaptive Enhancement (P/A) | Estimates foreground primary and ambience, controlling how much ambience reaches the sides/rear. Primary can go to front stereo speakers or a pure-DSP coherent center. |

**Primary–Ambient decomposition (P/A)** separates foreground and ambience from stereo and can solo either path. As of 0.18.1, NMF/WPE residual refinement, Music Understanding instrument guidance, the old E4/E7 models, multi-resolution analysis and adaptive diffusion are **completely removed**: they either added multi-fold preparation cost without consistent benefit, or degraded both fidelity and externalization in listening-library tests. Deleted keys in legacy JSON are ignored or fall back to new defaults on decode, and deleted enum strings decode safely to new defaults; compatibility with older-version configurations is no longer guaranteed. Pure-DSP residual routing remains in `ResidualRouting.swift`. Apple Music library sign-in and streaming use MusicKit only and are unrelated to instrument analysis. The offline `SpatialParameterPredictor` (parameter search prediction) is retained; `JacketAnalyzer` no longer links `MusicUnderstanding.framework`.

**Pure-DSP coherent center (L/C/R)** is available under Adaptive with the covariance model (P/A active and ambient blend > 0). Switch between independent center and a front pair with `chooseFront(.center)` / `chooseFront(.pair)` under the Front Layout menu; The LCR switch itself is off by default (front pair preserves the original M/S balance); when manually enabled, `next.centerAllocation` starts at 0.35 (lowest-cost point in our measurements). It is a spatial-imaging tradeoff (tighter center image and lower IACC), not a fidelity upgrade: full-track spectrum/comb deviation increases with ratio and higher ratios cost side fidelity. `ResidualRouting.allocate` tracks continuous 40 ms primary/side energy envelopes across spans, computes coherence and subtracts `d = m × centerAllocation × coh²` from left/right while writing the center bus. It satisfies exact fold closure (`l' + center = l`) and uses pure Swift rather than NMF or C++.

**Decomposition models**: all three tiers (Simple / Advanced / Expert) offer five kernels — **Covariance v1**, **Wiener P2**, **APES**, **Robust Wiener (`enhanced`)** and **Classic PCA (`classic`)**. For the covariance family, `SpatialModelVersion` now has exactly three cases — `legacy` (v1, `spatial-stack-v1`), `paramWiener` (P2, `pa-param-wiener-v1`) and `priorAPES` (APES) — identical in `selectable` and `known`. P2 strongly suppresses ambience-to-primary leakage, Robust Wiener balances decorrelation and ear-spectrum fidelity, Classic PCA is ultra-transparent and cheap on CPU, and v1 with confidence protection is balanced. Transient/bass protection gains are fixed internal defaults rather than user sliders; **statistical confidence shrinkage** (`primaryStatisticalShrinkage`) sits in the Advanced tier.

**Ambient routes** (**3 total**): **four-channel surround bed** (`.quad`, true 4-channel surround format and the default), **side/rear discrete point sources** (`.points`, also the P/A adaptive reference choice) and **four-way diffusion** (`.diffuse`, with optional parameter-mapped scene `parametricScene`). The old stereo bed (`.bed`) and multiband diffusion (`.multiband`) routes have been removed entirely.

**Room acoustics** has **2 engines**, with **Apple Reverb** as the new default:

- **Apple Reverb**: shared `AVAudioEnvironmentNode` factory reverb. Light, low-overhead width. Its toggle is labeled "Enable Apple Reverb" and gates the entire Apple wet signal. The strong controls are `sideReverbBlend` and that toggle. Factory presets do not read `lateRt60Seconds`, `earlyLevelDb` or `lateDampingHz`, and the UI states this in inactive reasons rather than showing fake knob effects.
- **Frequency-dependent image + Jacket late tail** (`calibrated`): early reflections are fixed at 6 strictly symmetric first-order image paths (per-path EQ and point sources), and the independent late field can be stereo or an **eight-channel FDN** (`next.fdnEnabled`, promoted to Advanced and the recommended late-field option — head-to-head it beats plain Apple on ear-spectrum transparency and comb while widening slightly, at higher preparation cost). Its toggle "Late reverb switch" turns off only the independent tail and keeps early reflections; `earlyLevelDb` feeds `DirectionalRoom.earlySend`. Per-source delays and band levels can be inspected, and decay curves are measured on this independent late network.

On layouts such as M/S Three where the calibrated room path is not used, `effectiveRoomEngine` falls back to `.apple` when `next.room == .calibrated` while keeping the stored preference. Binaural impulse responses can be measured offline when supported by the system mixer. [Room guide (Chinese)](Docs/DirectionalRoom.md)

**Binaural rendering** defaults to **HRTF HQ** (Apple high-quality binaural), with an optional **real-time experimental PHASE backend** (`next.backend` is in the parameter catalog with default `HRTF HQ`; all 8 bundled presets use `HRTF HQ`). PHASE works for local playback in **Virtual Speakers** or **Adaptive Enhancement** layouts and renders in real time to the **system default output device** (since Build 97, Hog exclusivity is auto-bypassed in PHASE mode and the selected output is synced as system default while user's Hog preference is preserved for HRTF HQ; physical sample format and volume are not taken over). Its strength is lower interaural crosstalk and stronger lateral level contrast; on the same Jacket P/A buses its dry spectrum shape and IACC stay close to HRTF HQ, so it does not automatically widen a narrow mix. Limits: the public SDK has no offline PCM pull API, so **offline WAV export and offline scoring use HRTF HQ** (explicitly labeled as an HRTF HQ proxy in result `notes` and UI badges/warnings when PHASE is selected). Room acoustics map to **PHASE's built-in spatial reverb** (attached to front point sources only, with 4 effective controls: room toggle, factory preset, `sideReverbBlend` and late-reverb toggle). Jacket's post limiter `outputLimiter` is **not attached** (static headroom and volume are applied via `PHASEListener.gain` attenuation; peaks above 0 dBTP rely on downstream Core Audio attenuation). Live external input forces HRTF HQ, M/S Three and Crossfeed layouts fall back to HRTF HQ, and an active custom HRIR replaces the binaural backend. Dry fixed-pose stereo speakers can still load custom HRIR / BRIR.

**Head tracking** works with a camera, motion sensors in compatible headphones, or Apple system-managed head tracking. For camera tracking, face the screen and calibrate, then turn slowly and check whether front sources stay put. Yaw direction sign is calibrated per source (local yaw calibration buttons and JSON fields are retained), with optional short-term yaw prediction. The **Head Tracking simple card** directly exposes **Tracker Source** and **Head Tracking Sensitivity (yaw gain, 0.2×–3.0×)**: 1.0× is unity following, above 1 amplifies yaw and below 1 attenuates it. It takes effect for manual sources (camera / headphone-sensor Jacket pipelines); under Apple system-managed tracking, smoothing, limiting and prediction are handled natively by the system.

### Settings and measurements

Settings search matches both plain Chinese names and English terms, then switches to the owning page, menu tab and lowest tier that renders the control before scrolling and highlighting it. Settings are grouped into Listening, Spatial & Measurement, Devices & Signal, and System, and the settings window freely resizes and adapts its layout.

- **Sound Home**: 4 one-click listening targets, 5 macro controls, live signal-chain overview (no internal stage-number column) and static parameter health checks.
- **Spatial Tuning** (`spatialMain`): a segmented menu at the top (same `.pickerStyle(.segmented)` style and padding as Spatial Probe & Lab) switches between **Decomposition & Protection / Ambient Send / Front Layout / Room Acoustics**. Only the active menu panel is shown, with no long stack of collapsible cards and no internal L-number badges or jump capsules. The toolbar keeps the master spatial toggle, signal-chain summary and Simple / Advanced / Expert switch, and the shared draft bar stays at the bottom (Apply Changes / Undo, live vs graph reconnect vs re-prepare status). The parameter catalog has **81 keys** (since Build 94, including the re-added `next.backend`), each backed 1:1 by a control branch.
- **Binaural & Head Tracking** (separate sidebar page, scope `binauralHead`): top menu switches **Binaural Rendering / Head Tracking**. The simple Head Tracking card exposes tracker source and yaw sensitivity directly; Advanced adds max yaw limit, short-term prediction and direction calibration. Binaural Rendering offers the backend picker (default `HRTF HQ`, optional experimental `PHASE` with proxy/limiter/output notes) and custom HRIR/BRIR controls. Both pages share the same spatial draft and bottom Apply bar. Note: ambient send moves estimated ambience to the surround buses rather than making it louder (unsent ambience stays in front), and a master blend of 0 bypasses local P/A decomposition.
- **Output & Levels**: combines output device, volume, whole-track peak headroom / loudness normalization and the post-binaural limiter. The `outputLimiter` switch lives directly inside the Digital Level & Loudness card (`param:outputLimiter` anchor).
- **Spatial Probe & Lab**: synthetic probe health checks, joint preset/parameter optimization, direction and calibration scans, chain checks and a real-library random-sampling benchmark with strictly disjoint dev/holdout tracks. All scoring renders binaurally offline through HRTF HQ; metrics are digital-domain proxies, not headphone frequency response or subjective listening. [DSP hierarchy & settings architecture (Chinese)](Docs/DSP-Hierarchy-and-Studio.md) · [Probe & evaluation methods (Chinese)](Docs/Spatial-Lab-Evaluation.md)

[Spatial probe guide (Chinese)](Docs/Spatial-Probe.md) · [Spatial settings and measurements (Chinese)](Docs/Spatial14.md) · [M0–M7 presets](Experiments/014/Presets)

### Signal path

```mermaid
flowchart TD
    A["Decode and optional SRC"] --> B{"Mode"}
    B -->|Off| C["Stereo"]
    B -->|Crossfeed| D["Electrical-domain crossfeed"]
    B -->|Speakers or M/S| E["Front sources"]
    B -->|Adaptive| F["P/A decomposition and protection"]
    F -->|Primary: pair or coherent center| E
    F -->|Recorded ambience| G["Ambient route (quad / points / diffuse)"]
    E --> H["HRTF HQ binaural renderer"]
    E --> I["Optional Apple Reverb or calibrated image room + independent tail"]
    I --> H
    G --> H
    H --> J["Optional post limiter → Headphones or DAC"]
    C --> J
    D --> J
```

The progressive-start switch, start-policy summary and primary/ambience solo selectors live in the Spatial Tuning → Decomposition & Protection tab; streaming window analysis (`streamingAnalysis`) is also shown there according to its tier. Conditions that are not met disable the toggle while preserving its preference.

Dry, fixed-pose stereo speakers can use [custom HRIR, BRIR and headphone compensation](Docs/SOFA-HRIR-Reference.md) at matching sample rates, with tracking and artificial room disabled, on local tracks up to ten minutes. Optional linked PCM limiting uses the configured peak target. Whole-track peak protection and downward loudness adjustment enforce the peak ceiling only on rendered PCM, avoiding redundant dry peak cuts. A measured BRIR supplies its own room. [Measurement scope](Docs/Validation.md)

### Signal-path inspection

Playback Diagnostics shows the prepared and connected stages, including decode format, actual SRC, static gain, component analysis, source allocation, room, binaural renderer, device and scheduling. Expand the effective parameters, sampled PCM RMS/peaks and preparation timeline, or copy the diagnostic JSON. The spatial geometry, M/S bands, room decay and synthetic measurements complement these records. Apple’s internal HRTF and the DAC analog output are not directly observed.

[Settings mind map](Docs/Jacket-Settings-Mindmap.html) · [Settings-to-processing audit](Docs/PipelineAudit.md) · [Documentation index](Docs/README.md)

## Export and audition

Export a local track as stereo Float32 WAV. The full mix is the default. When soloing, you can explicitly choose that stem. Export follows the effective windowed or whole-track playback plan and uses a fixed orientation, including manual yaw. Dynamic tracking and listening volume are excluded. All exports use the local offline rendering pipeline (HRTF HQ).

Direct audition replaces the current queue and bypasses spatial processing for the exported file. Disable extra spatial processing in other players too. Jacket reads back and verifies the rendered PCM before saving. This check ends before the system volume and physical output.

## External input

Under Settings → External Input, select an active audio process such as IINA and a physical output. The native process tap silences the selected process’s direct output during capture. Alternatively, route the player to BlackHole 2ch and select it as input. Both paths support live P/A (causal single-window v1 online model with ±3000 ppm ASRC) with buffering latency. [Setup and limitations (Chinese)](Docs/ExternalInput.md)

## Listening presets

Eight bundled presets ship in `Resources/Presets/` (also copied into the DMG): **Externalization** (`EXT`), **Fidelity** (`FID`), **Center Imaging Lock** (`CTR`), **Cinema Immersion** (`CIN-1`, extreme surround with anchored dialogue and 8-point FDN hall late field, progressive streaming on) and **Extreme Externalization** (`OUT-1`, bass externalization push with LCR off and distance-ratio room emphasis). All eight use the `adaptive` layout, HRTF HQ and linear output (`peakProtection = false`, `normalization = false`, `outputLimiter = false`):

| Preset | Decomposition model | Ambient route & sends | Front | Room | SRC |
| --- | --- | --- | --- | --- | --- |
| `EXT-1` | Robust Wiener (`enhanced`) | Quad surround bed (`.quad`), Mid 0.40 / Side 1.00 | ±32° | Light Apple Reverb (`smallRoom`, `sideReverbBlend` 0.12, `lateLevelDb` −24 dB, Apple Reverb enabled) | Jacket 2× Halfband FIR |
| `EXT-2` | Wiener P2 (`pa-param-wiener-v1`) | Quad surround bed (`.quad`), Mid 0.35 / Side 0.95 | ±30° | Same light Apple Reverb as EXT-1 | Jacket 2× Halfband FIR |
| `FID-1` | Classic PCA (`classic`) | Four-way diffuse (`.diffuse`) + parametric mapping, Mid 0.12 / Side 0.30 | ±30° | Dry (`erEnabled = false`, `adaptiveRoom = false`) | Jacket 2× Halfband FIR (per-family spec) |
| `FID-2` | Covariance v1 (`spatial-stack-v1`) + primary confidence protection | Four-way diffuse (`.diffuse`) + parametric mapping, Mid 0.12 / Side 0.30 | ±30° | Dry (`erEnabled = false`, `adaptiveRoom = false`) | Jacket 2× Halfband FIR (per-family spec) |
| `CTR-1` (Voice Lock) | Covariance v1 | Quad bed `.quad`, Mid 0.08 / Side 0.35 | L/C/R on (`lcrAmount` 0.22), ±30° | Dry | Jacket 2× Halfband FIR (per-family spec) |
| `CTR-2` (Stable & Wide) | Covariance v1 | Quad bed `.quad`, Mid 0.15 / Side 1.00 | L/C/R on (`lcrAmount` 0.26), ±28° | Light Apple `smallRoom` (send 0.12, level −26 dB) | Jacket 2× Halfband FIR (per-family spec) |
| `CIN-1` (Cinema Immersion) | Wiener P2 (`pa-param-wiener-v1`) | `.diffuse` E6 ±65°/±128°, Mid 0.42 / Side 1.00 | ±46°, L/C/R on 0.26 (tracking on, `0.98`) | 8-point FDN `mediumHall` (design LF RT60 1.26 s, late −13 dB) | Jacket 2× Halfband FIR (per-family spec) |
| `OUT-1` (Bass Externalization) | Wiener P2 (`pa-param-wiener-v1`) | `.points` ±115°, Mid 0.45 / Side 1.00 | ±58°, L/C/R off (tracking on, `1.0` world-lock) | 8-point FDN `mediumRoom` (design RT60 0.70 s, late −9 dB) | Jacket 2× Halfband FIR (per-family spec) |

Starting in Build 96, all six presets pair `HRTF HQ` with Jacket 2× upsampling (`filter44k` Halfband 19 kHz/120 dB, `filter48k` Halfband 19 kHz/140 dB; measured HRTF HQ at 2× retains +0.64/+1.60/+2.29/+3.06 dB more at 16/18/19/20 kHz than native 48 kHz). On 72 held-out tracks × 64 scenes, the light Apple room added no statistically significant comb growth (95% CI crosses zero) while significantly lowering IACC. Apple factory reverb ignores RT60 controls, so no RT60 is specified. FID presets stay dry to preserve original coherence. Tracking defaults: `EXT` presets enable head tracking at sensitivity `2.0`; `CTR` presets enable tracking at near-unity sensitivity (`0.99` / `0.98`); `CIN-1` (`0.98`) and `OUT-1` (`1.0` world-lock) also enable tracking by default with a low-latency filter chain (`smoothing` 0.85, `oneEuroMinCutoff` 7 Hz, `predictionMS` 35 ms) to minimize center drift during head turns; `FID` presets keep tracking off. Held-out validation on 12 unseen vocal tracks (frozen before holdout) gave probe offsets of `0.189°` (`CTR-1`) and `0.128°` (`CTR-2`) under the new `.centerLock` scorecard goal (Chinese UI: 「中心结像稳定」, the 4th target perspective in Probe & Evaluation), compared with `52.66` / `48.88` scores for `FID-2` / `EXT-1` (`CTR-1` 73.26, `CTR-2` 75.96). These presets assume ample digital attenuation in Core Audio downstream of Jacket: true-peak readouts are informational only, not a safety gate. If playing through a chain without downstream attenuation, enable whole-track peak headroom or the post-binaural limiter manually on Output & Levels.

**Per-family filters and device-aware upsampling (Build 96)**:
- **Per-source-family filter specs** (`perFamilyFilterEnabled`, default ON): `filter44k` (Halfband 19 kHz / 120 dB, 65 taps / 0.726 ms) and `filter48k` (Halfband 19 kHz / 140 dB, 65 taps / 0.667 ms) are stored and edited independently; presets carrying `filter44k`/`filter48k` enable it automatically, and presets without them fall back to the unified `filter`.
- **Built-in endpoints** (e.g. `External Headphones`): default to `familyFactor` (existing 2×/4× family or fixed-96 kHz preference).
- **External devices (e.g. USB DAC) without spatial audio**: default to `deviceMaxRate` (target the device's highest reported input rate, chosen per device UID, keeping non-spatial autonomy in the user's hands). A 192 kHz whole-track memory guard is ON by default (5-minute stereo Float32 track ≈ 439.5 MiB at 192 kHz vs ≈ 879 MiB at 384 kHz) and can be switched off to allow up to 384 kHz; `deviceFamilyMaxRate` (highest same-family 4×/2×/1×) and `familyFactor` remain selectable.
- **External devices with spatial audio**: target rate is capped at 2× family rate (44.1k→88.2k, 48k→96k; sources already above 2× pass through natively), overriding `deviceMaxRate`, 4× and fixed-96 preferences while spatial is on; preferences restore when spatial is turned off.
- **Linear phase / low pre-ringing / 18 kHz rule**: when a Halfband base spec meets a non-2× target, playback, WAV export and the filter preview graph all use a Kaiser 18 kHz / 120 dB linear-phase polyphase fallback (measured 0.0000 dB deviation 0–18 kHz, pre/post ringing energy −48.9 dB at 44.1k and −70.9 dB at 48k outside ±0.5 ms, fewer taps and shorter delay than 19 kHz Kaiser specs). User-authored non-halfband specs are never rewritten (non-2× still enforces linear phase). Since Build 97, local playback also writes the device's nominal sample rate (`kAudioDevicePropertyNominalSampleRate`, shown in Audio MIDI Setup) when not in Hog mode, provided the device supports it and clock changes are allowed. In Hog mode, pausing for ~1.5 seconds optionally releases Hog (default on) and playback re-acquires Hog and restores the target clock before resuming. PHASE mode auto-bypasses Hog so macOS never moves system default away from the Hogged device and strands PHASE audio on speakers.

Presets can be applied directly (with a diff and safety confirmation), loaded into the spatial draft for editing, exported as JSON, or copied to your preset library. Devices, hardware volume, exclusive access and capture sources stay local, and local head-yaw calibration is preserved. Legacy JSON containing deleted fields or deleted enum strings will have those keys ignored or safely fall back to new defaults. [Detailed preset notes (Chinese)](Resources/Presets/README.md)

## Upsampling and output

Under Settings → Upsampling & Filters, choose Jacket FIR or a system sample rate converter. At 2×, 44.1 kHz sources play at 88.2 kHz and 48 kHz sources at 96 kHz. Available ratios depend on the filter and output device.

With Jacket FIR, adjust the passband, stopband attenuation and phase, then inspect the impulse response and ringing. The lower-left corner of the sidebar shows the source format and device sample rate separately. [Filter measurements](Docs/SRC.md) · [Performance and validation](Docs/Validation.md) · [P/A model](Docs/PrimaryAmbientModel.md) · [Preset notes (Chinese)](Resources/Presets/README.md)

## Permissions and privacy

Jacket processes camera frames locally in memory without saving or uploading them. Web playback uses the macOS system output; web DSP is suspended until its process scope can be isolated reliably. The optional download environment mounts a dedicated session folder. You may need to sign in again. Older containers and data are left intact. Read the [privacy policy](PRIVACY.md) and [security notes](SECURITY.md) before enabling it.

## Build from source

On an Apple Silicon Mac with the Swift toolchain installed, run the following command from the repository root. It builds the app, runs offline checks and writes the verified disk image to `dist/`.

```zsh
zsh Scripts/package.sh --dmg
```

[Report an issue](https://github.com/MAXYXAM12/Jacket/issues) · [Contributing](CONTRIBUTING.md) · [GPL-3.0-or-later](LICENSE) · [Name and icon](TRADEMARK.md)
