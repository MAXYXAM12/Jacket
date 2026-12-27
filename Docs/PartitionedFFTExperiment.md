# Partitioned FFT experiment

This is a portable mono FIR research component, not a playback backend. The current app routing, direct HRIR path, calibration and defaults are unchanged.

For a block size **B**, split the FIR into B-tap sections, transform each with a 2B-point complex FFT, and retain a ring of past input spectra. Output block m is the inverse FFT of the sum of H[p] × X[m−p]. Overlap-add the previous block's upper half into the current block's lower half. Initial state is zero and reset restores it.

One call consumes exactly B samples and emits B causal samples at their original timeline positions. A caller starting with individual frames still incurs the buffering needed to collect B samples; that delay is separate from FIR phase/group delay and device latency. Pad the last partial block, pass zero blocks for the remaining tail, and trim to input length + FIR length − 1.

Run `bash Scripts/check-partitioned-fft.sh` with a Swift toolchain. Tests compare with time-domain convolution and exercise impulses at partition boundaries, non-power-of-two FIR lengths, final tail, reset, and rejects. This implementation uses portable Double FFTs; it is not a real-time performance claim, and Swift value copies can allocate. Build/reset outside the callback and use bounded audio-domain input amplitudes. No filter switching is implemented: crossfading two independently initialized engines without priming their input history can lose the existing tail, so production switching is deferred.
