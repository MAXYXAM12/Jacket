# Jacket PA Lab 0.9.8 — local audition build (43)

Derived from v0.9.7, not an official release. Historical experiment, included for reproducibility.
The original PrimaryAmbientProcessor is unchanged and remains available as Classic PCA.
The Enhanced engine uses an approximately 43-ms STFT (1024/2048/4096/8192/16384 etc. as appropriate; 2048 at 48 kHz, 4096 at 96 kHz), 75% overlap, centered triangular covariance with approximately +/-80 ms support, a rank-one covariance projector with a coherence-conditioned diagonal-imbalance constraint and debiased Wiener scalar, orientation- and energy-aware neighboring gain smoothing, broadband/local positive spectral flux onset protection, and low-frequency identity blending. Both paths retain the exact time-domain complementary residual within floating-point precision. Ambient amount redistributes residual rather than adding it. No semantic sound-source extraction, source localization, final binaural-output limiter or changed HRTF backend.

## Audition
Open local files, enable Spatial Audio, select Adaptive Enhancement, choose Enhanced or Classic, and Apply. Comparisons require offline preparation; keep geometry, listening offset, volume and ambient amount the same. Start at 0.5 ambient amount, 0.85 imbalance constraint, 0.65 transient protection and 0.60 bass protection. Solo Primary/Ambient or Combined without repartitioning. Component solos are not loudness matched. Lower volume before comparisons. The separate app ID and PA Lab library directory avoid replacing existing Jacket settings and library. Use local files only for this evaluation.

## Synthetic checks (48 kHz, protection disabled unless indicated)
- Rank-one, hard panorama, polarity-inverted stereo, zero input and short input: pass.
- Uncorrelated asymmetric noise residual energy / input energy: 0.221 Classic, 0.430 Enhanced. More residual is desirable for this particular synthetic scenario, not universally.
- Known coherent direct plus independent diffuse noise normalized primary MSE: 0.07556 Classic, 0.07599 Enhanced; near parity, not an accuracy improvement in this case.
- Low-frequency residual energy ratio: 0.52584 unprotected, ~0 fully protected.
- Onset residual energy ratio: 0.00271 unprotected, 0.00090 fully protected.
- Both DSP test suites pass; real hardware/UI audition is not yet verified.
