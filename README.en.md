# Jacket

**A native macOS music player with customizable 2× FIR upsampling, primary/ambient (P/A) spatial decomposition, L/C/R coherent center, head-tracked binaural rendering, and a built-in spatial probe & optimizer lab.**

[中文主页](README.md) · **[Download Jacket 0.18.0 (Official Release)](https://github.com/MAXYXAM12/Jacket/releases/tag/v0.18.0)** · [Bundled Presets Guide](Resources/Presets/README.md) · [DSP & Settings Hierarchy](Docs/DSP-Hierarchy-and-Studio.md) · [Verification Report](Docs/Report-kimi.md)

Jacket runs natively on Apple Silicon Macs, combining local music playback, precision sample-rate conversion, primary/ambient separation, HRTF binaural rendering, room acoustics, head tracking, and a digital-domain measurement and preset-optimization lab in one app.

---

## Important: Completely Uninstall Older Versions First

**Jacket 0.18.0 does NOT maintain configuration compatibility with older versions** (including prior previews, `0.16.x`, `0.17.x`, and local `0.18.1` test builds). The parameter catalog (now 81 keys), preset schema handling, and settings UI were rebuilt; Music Understanding, NMF/WPE refinement, and several legacy layout/routing/room branches were removed. Overwriting an old app bundle or keeping old preferences and local state can leave deleted keys or changed parameter semantics behind.

**Perform a clean uninstall before installing 0.18.0.** These steps only remove Jacket's own data and **never delete your music files on disk**. If you created custom presets in an older version that you want to reference, export them to JSON first.

1. **Quit Jacket** (`⌘Q` or from the menu bar).
2. **Remove the old app bundle**:
   ```bash
   sudo rm -rf /Applications/Jacket.app
   ```
3. **Remove old Jacket preferences and local app state**:
   ```bash
   defaults delete app.jacket.audio 2>/dev/null || true
   rm -f ~/Library/Preferences/app.jacket.audio.plist
   rm -rf ~/Library/Caches/app.jacket.audio
   rm -rf "$HOME/Library/Application Support/Jacket"
   rm -rf "$HOME/Library/Saved Application State/app.jacket.audio.savedState"
   ```
   > `Application Support/Jacket` contains Jacket's library index (`Library.json`), custom presets, and spatial calibration cache. After wiping it, simply re-add your music folders on first launch.
4. **Install fresh**: Download `Jacket-0.18.0.dmg` from [Releases](https://github.com/MAXYXAM12/Jacket/releases/latest), mount it, and drag `Jacket.app` into `/Applications`.
5. **First launch**: The app is built for Apple Silicon and ad-hoc signed (not notarized), requiring **macOS 14.2+**. If Gatekeeper blocks opening, right-click `Jacket.app` → **Open**, or run:
   ```bash
   xattr -dr com.apple.quarantine /Applications/Jacket.app
   ```
   Verify your download with `shasum -a 256 -c Jacket-0.18.0.dmg.sha256`.

> **Output level note**: All 8 bundled presets run a pure linear path (`peakProtection`, `normalization`, and the post-binaural limiter are all off), **assuming sufficient digital attenuation in Core Audio downstream of Jacket**. True-peak (dBTP) readouts are informational only and do not gate or limit audio. If driving a power amp with no downstream attenuation, enable peak/limiter protection under **输出与电平 (Output & Levels)**.

---

## Highlights

- **P/A decomposition (5 model options)**: Classic PCA, Robust Wiener, Covariance v1, Wiener P2, and APES, with model-specific protection controls that clearly show when a parameter is inactive for the selected model.
- **Ambient routing & parametric scene mapping**: Quad ambient bed (`.quad`), four-way diffuse (`.diffuse`), or discrete side/rear point sources (`.points`), with E6 parametric scene mapping and independent Mid/Side sends.
- **Front layouts & pure-DSP L/C/R center**: Stabilizes phantom-center vocals and imaging against left/right drift without external separation models.
- **Two room engines**: Lightweight `Apple Reverb` (factory presets + send/level) and `分频镜像 + Jacket 晚混响` (geometric early reflections plus an 8-line FDN late field with adjustable RT60 and damping). Apple Reverb ignores the FDN RT60/damping fields by design.
- **Binaural rendering & head tracking**: `HRTF HQ` by default (supports offline WAV export and probe scoring), custom HRIR/SOFA support, head-tracking sensitivity **0.2×–3.0×**, smoothing/prediction, and yaw limits. An experimental real-time `PHASE` backend is also available (limitations below).
- **2× FIR upsampling & per-family filters**: Separate Halfband specifications for 44.1 kHz-family and 48 kHz-family sources, automatic Kaiser fallback for non-2× targets, and device-aware sample-rate policies for external DACs.
- **External live input**: Real-time causal spatialization with ±3000 ppm ASRC clock servo (fixed `HRTF HQ`, front stereo topology — see [Docs/ExternalInput.md](Docs/ExternalInput.md)).
- **Offline WAV export** of Jacket's spatial/binaural render for listening comparisons on other systems.
- **Spatial Probe & Optimizer Lab**: Instant static lint checks, offline binaural checkups, multi-parameter optimization, real-library sampling tests, direction/head-turn and room calibration, and signal-chain audits.

## Settings Layout (0.18.0)

The settings window is **freely resizable**, sidebar search jumps straight to parameters, and edits apply as a draft via **应用更改 (Apply Changes)** or **撤销 (Undo)**.

- **声音主页 (Sound Home)** & **参数预设 (Presets)**: Listening overview, and browsing/applying/importing/exporting presets.
- **空间调校 (Spatial Tuning)** — menu-driven into four modules (no L-number labels):
  1. `分解与保护` (Decomposition & Protection)
  2. `环境发送` (Ambient Send)
  3. `前方布局` (Front Layout, including L/C/R)
  4. `房间声学` (Room Acoustics)
- **双耳与头动 (Binaural & Head Tracking)** — its own sidebar page, split into:
  1. `双耳渲染` (Binaural Rendering: `HRTF HQ` / experimental `PHASE` / custom HRIR)
  2. `头动追踪` (Head Tracking: enable toggle, **sensitivity 0.2×–3.0×**, manual yaw, smoothing & prediction)
- **探针与评测 (Probe & Lab)** — five tabs: `体检与对比` (Checkup & Compare), `统筹寻优` (Optimize), `曲库实测` (Library Tests), `方向与标定` (Direction & Calibration), `链路检查` (Chain Audit). Four scoring goals: Externalization, Fidelity, Balanced, and **Center Lock** (`中心结像稳定`).
- **输出与电平 (Output & Levels)** / **升频与滤波 (Upsampling & Filters)** / **外部输入 (External Input)** — device, Hog/clock and level management; upsampling factor, filter specs and device policies; live external input.
- **播放诊断 / 外观 / 关于 Jacket** — playback diagnostics, appearance, and version info.

## Eight Bundled Presets

All bundled presets use `HRTF HQ`, Jacket 2× upsampling (Halfband 19 kHz/120 dB for 44.1k-family, 19 kHz/140 dB for 48k-family), and pure linear levels. Full parameters and held-out measurements are in the [Presets Guide](Resources/Presets/README.md) (Chinese).

| Preset | Goal | Summary |
| --- | --- | --- |
| **EXT-1 · 稳健环绕外部化** | Externalization | Robust Wiener + quad ambient bed + light Apple `smallRoom`; head tracking on, sensitivity **2.0** |
| **EXT-2 · P2 清透宽场** | Externalization | Wiener P2 + quad ambient bed; cleaner separation and lower coloration, sensitivity **2.0** |
| **FID-1 · 经典 PCA 保真** | Fidelity | Classic PCA + very low ambient sends (Mid 0.12 / Side 0.30) + dry room; minimal spectral/comb error |
| **FID-2 · v1 置信保真** | Fidelity | Covariance v1 + confidence protection + minimal ambient sends + dry room |
| **CTR-1 · 人声钉心** | Center lock | Covariance v1 + pure-DSP L/C/R (0.22) + conservative sends + dry room |
| **CTR-2 · 稳心宽场** | Center lock (wider) | L/C/R (0.26) + high Side send (1.00) to compensate width + light Apple room |
| **CIN-1 · 极端沉浸影院** | Extreme cinema immersion | Wiener P2 + E6 diffuse surround + L/C/R dialogue anchoring (~0.25° offset) + 8-line FDN hall; progressive streaming start |
| **OUT-1 · 低频极限外化** | Extreme externalization (incl. bass) | ±118° discrete side/rear points + ±55° front + Apple `mediumHall` smooth reverb (**echo-free redesign**) + full dry bass, tracking 1.0 |

## Upsampling, Clock & Hog Policies

- **2× with HRTF HQ**: Clean Apple HRTF HQ rendered at 2× retains roughly **+0.64 / +1.60 / +2.29 / +3.06~3.65 dB** more energy at 16 / 18 / 19 / 20 kHz compared with native 48 kHz (≤0.02 dB difference at or below 8 kHz).
- **Per-family Halfband + fallback**: Exact 2× uses Halfband (65 taps, 0.01 dB ripple, linear phase); non-2× targets from a Halfband base fall back to a Kaiser 18 kHz/120 dB linear-phase polyphase kernel. Playback, WAV export, and the filter preview share the same kernel-spec function.
- **External DAC policy**: Without spatial audio, upsampling defaults to the device's maximum supported sample rate (`.deviceMaxRate`, with a default 192 kHz memory guard that can be turned off up to 384 kHz). With spatial audio enabled, target rate is capped at **2× family rate**.
- **Upsampling position**: Jacket upsamples **before** P/A and HRTF HQ (Scheme A) rather than rendering binaural at source rate and upsampling afterward (Scheme C), which performed worse on ultrasonic imaging, high-frequency timbre, and moving-head tests (see [Docs/SRC.md](Docs/SRC.md)).
- **Hog & clock behavior**:
  1. **PHASE auto-bypasses Hog**: PHASE's internal output follows the macOS default output device, and enabling Hog causes macOS to reroute the default device. Under PHASE, Jacket releases Hog (preserving the user's Hog preference for `HRTF HQ`) and waits until the system default device and nominal sample rate are stable before scheduling, preventing audio leaking to speakers.
  2. **Nominal rate sync without Hog**: When Hog is off and the device is not exclusively owned elsewhere, Jacket syncs the device's nominal sample rate to its output target rate to avoid hidden Core Audio SRC.
  3. **Hog auto-release on pause**: By default, Hog is released after 1.5 s of pause and re-acquired on resume, re-locking the target sample rate (toggleable under **输出与电平**).

## Spatial Probe & Optimization Methodology

The lab avoids overfitting to a single test angle or one music genre by combining:

- **Static linting + digital checkup** under four scoring goals (imaging, externalization, separation, timbre, stability weights), plus one-click trap fixes into the draft.
- **Library sampling & held-out validation**: Preset selection separates tuning/development tracks from held-out tracks never used during search.
- **Perceptual proxy metrics** beyond IACC, ITD/ILD, spectral/comb error and Si-SDR: speech clarity C50, syllable-gap echo peak (`sylPeak`) to catch audible "re-saying" echoes, bass level & correlation, vocal azimuth bias and dynamic head-turn drift (`CenterLockProbe`).
- **Honest boundaries**: Digital scores use Apple's binaural renderer and reference HRTFs; they do not replace personal HRTF or headphone acoustics. See [Docs/Spatial-Lab-Evaluation.md](Docs/Spatial-Lab-Evaluation.md) and [Docs/Spatial-Probe.md](Docs/Spatial-Probe.md) (Chinese).

## Precision & PHASE Boundaries

- **Float64 kernels + Float32 buses**: Jacket's custom DSP math kernels (STFT, covariance/decomposition, filter design, FIR, FDN, linear algebra) mostly compute and store state in Swift `Double` (Float64), while inter-module audio buses and `AVAudioEngine` node connections use `Float32` (`.pcmFormatFloat32`).
- **PHASE boundaries**: `PHASE` is an experimental real-time local-playback backend. It does **not** support offline WAV export (Apple's macOS PHASE SDK has no offline PCM pull API), external live input, or Jacket's post-binaural limiter; room acoustics map to PHASE's own spatial reverb. All 8 bundled presets default to `HRTF HQ`.

## Build from Source

Requirements: Apple Silicon Mac, macOS 14.2+, Xcode / Swift toolchain.

```bash
# Release build, all 24 bundled gates, ad-hoc signing, and DMG packaging
zsh Scripts/package.sh --dmg

# Portability audit
bash Scripts/check-portable-development.sh
```

Build artifacts are written to `dist/`.

## Documentation & License

- [Release 0.18.0 Notes](Docs/Release-0.18.0.md) · [Verification Report](Docs/Report-kimi.md) · [Bundled Presets](Resources/Presets/README.md)
- [DSP & Settings Hierarchy](Docs/DSP-Hierarchy-and-Studio.md) · [SRC & Upsampling Position](Docs/SRC.md) · [External Input](Docs/ExternalInput.md) · [Listening](Docs/Listening.md) · [Validation](Docs/Validation.md)

Most in-depth technical docs are written in Chinese. Licensed under [LICENSE](LICENSE); see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) and [NOTICE](NOTICE) for third-party notices.
