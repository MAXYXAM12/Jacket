# SOFA HRIR reference

`SOFAHRIRReference` is a decoded-data research path, separate from Jacket's Apple renderers. By itself it does not open a binary `.sofa` file or ship sample data. A container loader must read the NetCDF/HDF5 dimensions and attributes, verify `SimpleFreeFieldHRIR` and `FIR`, check units and orientation, and pass the remaining arrays without silently dropping unsupported listener/emitter/receiver variation. NetCDF is not linked by the stock Jacket target.

- Supports measurement-by-receiver-by-tap FIR, two fixed receivers, one sampling rate, a fixed origin-centered +X-forward/+Z-up listener, one measurement radius, and per-dataset or per-measurement additional delay in samples. A missing decoded delay uses zero; a loader must check the actual convention version and default before omitting this field.
- Converts SOFA x-forward/y-left/z-up into Jacket x-right/y-up/z-back; positive SOFA azimuth is left. Receiver order is derived from the positions rather than assumed.
- Uses continuous inverse-chord-distance interpolation of the raw FIR taps and independent interpolation of explicit delay. Rejects queries whose nearest measured direction exceeds a configurable angular gap. This guards sparse coverage but does not infer a measured hull; interpolation outside a trustworthy region still requires a better coverage model.
- Returns a padded direct-FIR reference with integer or linearly approximated fractional delay. It does not align delay embedded in the taps, resample the dataset, implement partitioned convolution, estimate individualized HRTFs, or offer a production rendering mode. Raw FIR interpolation can color the result when embedded onsets differ; measure before any playback integration.
- Metadata can carry a license string, which is not a permission check. Use synthetic data or datasets explicitly authorized for the intended use. No measurements are bundled.

Reference: [SOFA SimpleFreeFieldHRIR](https://www.sofaconventions.org/mediawiki/index.php/SimpleFreeFieldHRIR).

## Offline binary bridge in this checkpoint

`Scripts/decode-sofa.py input.sofa decoded.json` reads a local file using Python netCDF4 and writes a new JSON file only. It checks explicit dimension names, units, fixed emitter/listener geometry and supported convention before decoding. `swift run -c release JacketAnalyzer sofa-reference decoded.json report.txt` validates the decoded form through the Swift reference. `Scripts/check-sofa-reference.sh` runs the binary-to-direct-FIR synthetic fixture. Install netCDF4 in a separate Python environment only for these commands; the Jacket app does not link NetCDF. The command is a converter only. To audition its output in Jacket, follow the steps below.

## Local offline listening adapter

In **Spatial settings → Renderer → 自定义 HRIR 参考播放 · 实验**, select a decoded SOFA JSON exported by the offline bridge. This choice is session-only. Select dry virtual stereo speakers and fixed forward pose, optionally enable linked sample-peak limiting, and use an output sample rate matching the dataset. The adapter prepares the whole local track using the two virtual speaker azimuths and four partitioned paths (two speakers × two ears), then schedules stereo PCM without a second HRTF. The selected Apple backend remains available as a fallback. The linked limiter uses the configured peak target; whole-track peak protection additionally measures and attenuates the rendered PCM using the estimated true peak. Dry and post-convolution measurements are reported separately. Clearing the dataset resumes the current track through the selected Apple path.

The research adapter uses a fixed 0.5 summation coefficient and a global fallback attenuation only if the rendered sample peak would exceed full scale. Quiet calibrated measurements are never amplified. Separate geometry/distance, head motion, rooms, external capture, BRIR, rate conversion, kernel switching during playback, and tracks longer than ten minutes are not supported by this route. FIR tails beyond the original track endpoint are not scheduled. Statistics and waveform are derived from pre-HRIR prepared audio, not a measurement of the final stereo buffer. No sample data or assets are provided. Before judging the listening result, level-match with the selected Apple route and confirm the renderer status.

## Audition in Jacket 0.14.1 · 在 Jacket 里试听

1. 在空间设置中选「虚拟双音箱」，关闭人工房间、头动追踪、手动偏航。可选启用自定义双耳联动 PCM 限幅。
2. 在渲染设置中导入转换后的 HRIR JSON，或导入符合下方格式的 BRIR JSON。
3. 播放不超过 10 分钟的本地双声道曲目。渲染采样率必须与测量文件相同；不满足条件时，播放器会提示并继续用原选后端。试听前先降音量。
4. 导入只在当前会话生效。可清除导入以返回原选后端。外部实时输入不使用这条静态预渲染路径。

- **BRIR**: JSON `format: "jacket-stereo-brir-1"` with `sampleRate`, `license`, and four arrays: `leftSpeakerToLeft`, `leftSpeakerToRight`, `rightSpeakerToLeft`, and `rightSpeakerToRight`. Both ears of each speaker must share a time reference and array length, up to 32,768 taps per response. It already contains the measured room; Jacket does not add artificial room reflections.
- **HpTF**: JSON `format: "jacket-hptf-1"` with `sampleRate`, `referencePlane`, and equal-length `left`, `right`, `target` linear amplitude arrays (34–4,097 points, uniform from DC to Nyquist). It is optional, limited to +4 / −8 dB, and bypassed on a rate mismatch. Use response grids measured at the same reference plane.
- Bring your own measurements or explicitly licensed data. No measurement files are bundled.
