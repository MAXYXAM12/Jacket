# Jacket spatial DSP roadmap

For current P/A, head tracking and FDN controls, see the [listening and measurement guide](Spatial14.md). The sections below describe earlier designs.

## 0.10.0

The local-file path now has two analysis schedules. The default estimates a track-wide covariance prior. The opt-in windowed path starts decoding, sample rate conversion and spatial separation before EOF. Both schedules can use NMF/WPE refinement, M/S sends and a separate Apple activity timeline. Direct speakers and adaptive playback can choose PHASE. The growing-buffer scheduler is limited to Auto and HRTF HQ.

See [listening notes](Listening.md), [measurements](Performance.md) and [source](../Sources/JacketCore/WindowedPreparation.swift). Future work includes a bounded playback ring, seeking with deterministic warm-up and comparing local priors with the whole-track baseline on real recordings. The following sections preserve the design and limitations of the earlier 0.9.x builds.

## 0.9.7 settings consolidation

Five selectable modes: Crossfeed, Virtual Speakers (room off = former Monitor, room on = former Room), M/S Three Sources, Ambience Bed, and Adaptive Enhancement (experimental). Legacy Natural Speakers remains readable for existing users. Room aliases map to the same six effective scale values. Offline DSP edits are applied explicitly and only relevant changes invalidate preparation; live pose and geometry remain adjustable. Hardware HRTF, transport, head-tracking, and final rendered peak behavior still require live verification. P2/P3 remain excluded.

## Integrated changes

| Area | State |
| --- | --- |
| Four-phase 32-tap windowed-sinc true-peak estimate | Wired into StreamAnalyzer; not certified BS.1770 |
| Spatial headroom | Optional static gain after preparation, conservative source-peak sum and 6 dB reserve for HRTF. Not a final-output ceiling guarantee |
| Settings updates | Compare complete SpatialPrepConfig; rebuild graph on layout change |
| Crossfeed | Correct causal fractional delay, bounded state, independent mode bypassing HRTF and room, center gain compensation |
| Virtual speakers | Monitor: no additional room or Crossfeed. Room: existing L/R direct layout, optional ER/late. Legacy speakerNatural remains for compatibility |
| Room processor | Correct allpass recursion, bounded ring history, persistent state, channel variants |
| M/S | Retained offline zero-phase bands; causal stateful reference and reconstruction tests |
| Adaptive enhancement | Experimental offline STFT/PCA-style covariance projection; primary and residual rendered via front point sources and ambience bed. Ambient amount is adjustable; P+A reconstructs input before spatial rendering |
| Multisource playback | Shared scheduled host-time start; actual synchronization still requires a live-device probe |
| Pose | Vision yaw/pitch with calibrated geometric fallback, source timestamps, time-based listener smoothing |

## Implemented reference kernels (not yet wired to the production transport)

- StreamingSpatialProcessor: causal block-based M/S, Crossfeed, monitor and stateful room processing. Allocates returned arrays; call on DSP worker, not a realtime callback.
- PrimaryAmbientProcessor: 1024-sample FFT and 256-sample hop by default, complex Hermitian covariance, soft eigenvalue confidence and reconstruction. The current path is offline; this is not semantic source separation, and ambiguous bins may contain both primary and ambience.
- BinauralConvolver: explicit directional HRIR, nearest-neighbor selection, FIR convolution and filter-change crossfade. Not a SOFA parser, sample-rate converter or partitioned FFT. No measured dataset is bundled.
- ImageSourceRoom and DiffuseFDN: six first-order shoebox reflection paths and an eight-line normalized Hadamard FDN. Directional paths and FDN channels still need to be connected to the binaural renderer and calibrated.
- BinauralMetrics: ITD correlation estimate, ILD, IACC, and explicit direct/reverberant response DRR. Not a perceptual score.

## Original P0/P1 milestones

- [ ] Final live binaural output true-peak monitor and optional transparent lookahead limiter. Validate headroom with head motion and all supported layouts. No hard ceiling guarantee in this checkpoint.
- [ ] Verify exact sample synchronization, live AVAudioEngine routes, Crossfeed bypass, adaptive bed, pose direction and pause/seek on macOS hardware.
- [ ] Replace whole-track production spatial transport with bounded decoding and per-layout streaming buffers; preserve filter state, cancellation, tail and seek/pre-roll; smooth parameters without clicks.
- [ ] Streaming STFT analysis with confidence-aware switching, transient-aware masks, source panning and matched loudness.
- [ ] SOFA AES69 importer, sample-rate conversion, coordinate and delay validation, interpolated HRIR, partitioned FFT convolution. Keep Apple backend available.
- [ ] Integrate directional room reflections and FDN output; measure RT60, EDT, IACC and DRR for calibrated presets.
- [ ] Quaternion-based pose transport, camera calibration and sensor/audio clock alignment; measure motion-to-sound lag.
- [ ] Benchmark M4 Pro CPU/memory/realtime performance at 48/96 kHz. Controlled, level-matched listening comparisons.

## Verification

Run on macOS:

    swift build
    swift run JacketChecks --spatial-dsp
    swift run JacketChecks --dsp-only

The GitHub P0/P1 snapshot was reconstructed locally with matching Git blob hashes for all build inputs. The arm64 Release build and both --spatial-dsp and --dsp-only checks passed, using Swift 6.4.4 with debug-info generation disabled in the restricted build environment. System AVAudioEnvironmentNode could not be initialized in the restricted environment, so actual Apple HRTF output, camera, motion sensors and hardware playback remain unverified.

The standard checks are offline. Explicit --hardware, --hog, and --spatial-live exercise system audio and hardware. Run only in an appropriate environment; avoid disrupting other playback.
