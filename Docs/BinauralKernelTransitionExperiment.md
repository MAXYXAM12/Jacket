# 0.16b/c binaural kernel transition experiment

This reference path is separate from playback settings and the live renderer.

- **Kernel transition:** Retain at most ceil((maxTaps−1)/B) raw input blocks. At a block boundary, prime the target FIR with prior input, then render old and new kernels in parallel with complementary raised-cosine weights. Equal paths retain unity rather than receiving the +3 dB midpoint boost of equal-power fading. Passing a new request while fading is rejected explicitly; reset discards the pending transition. One-sample fades select the new value immediately.
- **Room provenance:** Choose either a dry HRIR or a measured BRIR. BRIR means the caller must bypass additional modeled reflections and late reverb on that branch; `includesRoom` is exposed for a future renderer gate. The builder does not claim to identify a room from taps or parse an arbitrary BRIR file. It assumes causal, externally aligned taps at the declared sample rate.
- **Headphone compensation:** Cascade the optional per-ear HpTF FIR exactly once, at the kernel's sample rate. The correction's common linear-phase delay is reported separately from acoustic delay and transport buffering. The user must supply matching acoustic reference/target measurements; sample-rate validation alone cannot establish that.
- **Validation:** `bash Scripts/check-binaural-transition.sh` compares the waveform during a shorter-to-longer warm switch after the history ring has wrapped, and verifies that the folded BRIR/HpTF result matches two serial direct convolutions. It also checks mismatched-rate rejection.

Preparation allocates and replays history; it is not safe for a real-time callback. This work does not add motion-controlled switching, live BRIR/HpTF selection, latency matching of differently aligned kernels, crossfade cancellation between asynchronously prepared kernels, or measured headphone profiles.
