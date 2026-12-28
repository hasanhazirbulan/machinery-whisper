# Acoustic measurement and comparison

The “Phase” labels match the names used in the code: Phase 1 stored signal levels only, Phase 2 added spectral fingerprints, and Phase 2.1 added stream integrity checks.

## Data flow

AVAudioEngine verifies the built-in input in measurement mode. Analysis uses Float32 PCM from the first channel at the hardware sample rate. Channels are not mixed, which avoids phase differences and cancellation. Each measurement is about 10 seconds long and is bounded by its sample count. The stored duration is the number of processed samples divided by the sample rate.

The audio callback copies into a preallocated 131,072-sample buffer (2.7 s at 48 kHz) and checks that sample timestamps are continuous. Its short critical section is limited to the copy and the counters. A serial DSP queue on a 10 ms timer pulls at most 4,096 samples per cycle. If processing falls behind the input, the ring runs out of space and the measurement is rejected. An empty buffer, a stalled stream, a timestamp gap, or an overflow never produces a valid measurement. The FFT setup, window, and scratch arrays are reused for the whole measurement. The UI reads a snapshot without raw audio about 16.7 times per second. Cancelling stops the engine and timer, and no samples are stored.

The simulator sends deterministic 48 kHz motor harmonics through the same windows and validator. Test inputs include 440 Hz and 1,000 Hz sines, broadband noise with a fixed seed, silence, and a clipped signal. The production path uses only the real microphone.

## FFT and bands

- Sample rate `fs`, window length `N = 2048`, hop `H = 1024`. Only full windows are processed, and a final partial window is left out. Frequency resolution is `fs/N`: 21.53 Hz at 44.1 kHz and 23.44 Hz at 48 kHz.
- The arithmetic mean of the window is removed first. The periodic Hann window is `w[n] = 0.5 − 0.5 cos(2πn/N)`. Accelerate vDSP computes a complex forward FFT, and the DC bin of the output is set to zero.
- One-sided power is `P[k] = c[k] · |X[k]|² / (N · Σw²)`, with `c[k] = 2` for interior bins and `c[k] = 1` at Nyquist. Total power is the window energy, excluding DC, corrected by `Σw²`. Its unit is squared digital full-scale amplitude.
- The edges of the 32 bands are `e[i] = 80 · (min(8000, fs/2) / 80)^(i/32)`. The frequency range of each FFT bin is divided among the bands it crosses in proportion to the overlap. Each band’s relative power is `band power / total power in the analysis range`. Spectrum bars map `10 log10(share)` to a range of −60 to 0 dB, so they show relative power. The comparison chart shows shares as percentages.
- The dominant frequency is that of the bin contributing the most power to the analysis range, refined by parabolic interpolation over the log power of its neighbors and limited to the analysis range. It does not give the rotation speed on its own.
- The centroid is `Σ(f[k] · P_range[k]) / ΣP_range[k]`, in Hz. Spectral flatness is the range-weighted geometric mean power divided by the arithmetic mean power. A power floor of `10⁻²⁴` prevents logarithms of zero and division by zero.
- Window RMS is `sqrt(Σx²/N)`, peak is `max(|x|)`, and crest factor is `peak / RMS`. RMS and peak are shown in dBFS as `20 log10(max(amplitude, 10⁻⁶))`. The measurement’s overall RMS and peak are computed over every original sample, independently of the overlapping windows. dBFS is not a calibrated sound pressure level.
- The fingerprint stores the median and the median absolute deviation, across windows, of each feature and of the 32 band shares. The median shares do not have to sum to 1, and stored values are not renormalized later.

## Validity and storage

| Check | Provisional threshold | Policy |
|---|---|---|
| Sample rate | On a device, only 44.1 and 48 kHz, based on the tap format’s rate | v1, v2, v3 |
| Silent window | RMS < −60 dBFS (v1, v2) or < −75 dBFS (v3) | v1, v2, v3 |
| Too much silence | More than 20% of the expected windows | v1, v2, v3 |
| Clipping | Absolute amplitude ≥ 0.999 in at least one sample (v1, v2) or in more than 0.1% of samples (v3) | v1, v2, v3 |
| Valid windows | At least 8 windows and at least 80% of the expected windows | v1, v2, v3 |
| Missing or invalid data | Rejected on buffer loss, NaN, infinity, a spectral window that cannot be computed, an interruption, or an input change | v1, v2, v3 |
| Discontinuity | Rejected on a timestamp gap or overlap | v2, v3 |
| Duplicate buffers | `maximumDuplicateBuffers` = 0 | v2, v3 |
| Timestamps | Rejected if any transition cannot be verified (`requiresVerifiedTimestamps`) | v2, v3 |
| Format change | Rejected if the sample rate or channel count changes during the measurement | v2, v3 |

All thresholds can be configured in `MeasurementQualityValidator`. These provisional thresholds need calibration on real devices: silence (−75 dBFS), clipped fraction (0.1%), silence ratio (20%), valid window ratio (80%) and count (8), duplicate buffer limit (0), and host-time tolerance (half a buffer, at least 1 ms). The clipping threshold comes from the definition of Float32 full scale. Known PCM loss is never accepted. A 2,048-sample window limits how well close tones can be separated. Changes in the phone’s physical position affect the measurement.

The SwiftData change adds an optional fingerprint field to the existing `LevelMeasurement` model, so the existing store and app identity are kept. The fingerprint is a versioned JSON summary written in the same record as its measurement and identified by a UUID. The link to the fan profile uses the existing SwiftData relationship, while the machine name and speed are stored as they were at measurement time. Phase 1 levels and progress stay visible in history. Only valid fingerprints made with this build’s feature and FFT versions, from the same source and at the same speed, count as references. Old 8 kHz simulator demo records stay visible and do not block new 48 kHz demo references.

Policy v3 accepts quieter sound because measurement mode applies no automatic gain, so a quiet fan can read below −60 dBFS. Recordings below −60 dBFS are saved with a notice that background noise may affect them. It also lets a short knock pass, because medians over all windows ignore it.

## Automatic restart

Phones and iPads differ in how quickly the audio route settles and which notifications iOS posts. `MeasurementCapture` therefore discards an attempt and starts over, up to twice, after a transient problem: a format change, a stream gap, lost buffers, a route that has not settled, or a busy microphone. Each attempt uses a new `AVAudioEngine`. A saved measurement is always one continuous recording and is never stitched together. Silence, clipping, a real interruption, denied permission, and a profile mismatch are reported at once. An attempt that receives no audio for 3 seconds fails early.

Route notifications count only if the microphone itself changed, and interruption notifications only when an interruption begins. Screen auto-lock is off while recording.

The input identity is the microphone’s port UID plus the hardware model, because every iPhone reports the same UID. References restored to a different model are not compared with its microphone. The model name stays on the device.

## Comparison

`BandComparison` uses the first three references that were taken before the measurement and have the same `FingerprintCompatibility`. Without three references there is no comparison. Each band’s reference value is the median of its share in the three references. The difference is `(measured share − reference share) × 100`, in percentage points. Up to three bands with the largest absolute difference are shown, if that difference is at least 0.05 points. This threshold is for display only and is not a limit of statistical significance.

## Phase 2.1 · Reliability

### Timestamp integrity

The fields of `AVAudioTime` are validated independently in the tap callback. `sampleTime` is used only if `isSampleTimeValid` is true and the timeline’s rate equals the PCM format’s rate. `hostTime` is used only if `isHostTimeValid` is true and the value is not zero. `StreamContinuityTracker` evaluates each buffer transition in this order:

1. If both buffers have a `sampleTime`, the new start must equal `previous start + previous length`. A larger value is a gap, and the samples in between count as lost. A smaller value is an overlap. A difference of up to 2 samples is treated as rounding. The same start and length is a duplicate buffer.
2. Otherwise, if there is a `hostTime` anchor, frames are accounted for cumulatively: `drift = (hostTime − anchor) − samples accepted since the anchor / fs`. The transition is verified if `|drift| ≤ max(1 ms, 0.5 × buffer duration)`. This fallback catches losses of at least half a buffer but not smaller gaps.
3. If neither is available, the transition is marked unverified, and policies v2 and v3 reject it (`timestampUnavailable`). A discontinuity is never accepted silently.

A measurement’s integrity level is that of its weakest transition (`sampleTime` > `hostTime` > `unverified`) and is stored in the quality record. After a gap, overlap, or format change, the ring accepts no more audio, and the DSP queue publishes the error at its next step. An empty buffer or missing channel data counts as a lost buffer.

### Sample rate and format

The analysis rate is the rate of `inputNode.outputFormat(forBus: 0)`. The tap is installed with this format, and samples are neither relabeled nor resampled. A different `AVAudioSession.sampleRate` is treated as legitimate: the measurement continues at the tap rate, and the difference appears in diagnostics. The supported rates are 44.1 and 48 kHz. Other rates give a `sampleRate` error, and formats that are not Float32 or are interleaved with several channels give an `inputFormat` error. The FFT setup, window, and band weights are rebuilt from the actual rate for every measurement. Every buffer’s rate and channel count are checked during a measurement. A difference or an `AVAudioEngineConfigurationChange` stops the attempt with `formatChanged`. A profile rejects an input with a different rate with `profileInput`.

### Versions and historical quality

| Version | Value | Meaning |
|---|---|---|
| Schema | 1 = Phase 2 (`spectrum-v1`), 2 = Phase 2.1 (`spectrum-v2`) | Fingerprint JSON structure |
| Features | 1 | Feature extraction formulas |
| FFT | 1 | N, H, window, band edge formula, normalization |
| Quality | 1 = Phase 2 thresholds, 2 = 1 + stream integrity, 3 = 2 + quieter sound and brief clipping | `MeasurementQualityValidator.policy(version:)` |

Schema 2 fingerprints store explicit versions and a `QualityDecision` record containing the decision and the full thresholds of the policy used. The versions of schema 1 records are inferred as `AnalysisVersions.phase2`. Every fingerprint read is checked again only against the recorded policy of its own quality version, never against the current policy. This only detects corruption and tampering. If the stored policy differs from the one in the registry, or the version is unknown, the record stays visible in history but does not count as a reference. Policy entries are never edited, so changing a threshold requires a new version.

Comparability means that `FingerprintCompatibility` is identical: feature version, FFT version, the complete `SpectrumConfiguration`, sample rate, input identity, channels, demo or device, and speed. `FanProfile.comparableReferences(to:)` returns only that set. If the feature or FFT version changes in the future, old references stay in history and a new series is collected.

### Cache

`FingerprintCache` is an LRU cache of up to 512 decoded and consistency-checked fingerprints, keyed by the stored JSON. A changed payload has a different key, so an update can never return an old value. Entries of deleted rows are not requested again and are evicted when the limit is reached. Checks on row fields (version label, input, rate, channels, demo) run on every access. Failed decodes are cached too. The profile screen computes its counts once per render.

### Diagnostics (DEBUG only)

The “Developer diagnostics” section on the measurement screen shows the processing and session sample rates, input format, port type, FFT configuration, processed samples, window counts, buffer counts (total, missing, duplicate, discontinuities, lost samples), timestamp level and transition counts, invalid sampleTime and hostTime counts, format changes, tap-to-DSP latency (average and maximum), the longest DSP step, the result and rejection reason, and versions. “Copy summary” puts this text on the clipboard. It contains no raw audio, port UID, or personal data.

## Components

| Component | File | Responsibility |
|---|---|---|
| `SpectrumConfiguration` | AcousticDSP.swift | N, H, analysis range, 32 log band edges, sample rate validation |
| `FFTProcessor` | AcousticDSP.swift | Mean removal, Hann window, vDSP FFT, one-sided power. All scratch memory is preallocated |
| `AcousticFeatureExtractor` | AcousticDSP.swift | Bin-to-band weights computed once. Dominant frequency, centroid, flatness, crest factor, band shares |
| `MeasurementQualityValidator` | AcousticDSP.swift | Quality decision with configurable thresholds |
| `AcousticFingerprint`, `SpectralAnalysis` | AcousticDSP.swift | Versioned measurement summary without raw audio |
| `PCMBuffer` | AudioProcessingService.swift | Bounded ring buffer, continuity decision, loss, duplicate, and format counts, latency |
| `StreamContinuityTracker`, `StreamReport`, `ProcessingFormat` | StreamIntegrity.swift | sampleTime and hostTime verification, integrity level, tap format resolution |
| `AnalysisVersions`, `QualityDecision`, `FingerprintCompatibility` | AcousticDSP.swift | Versioning, stored quality decision, comparability |
| `FingerprintCache` | FanProfile.swift | Bounded, content-addressed decode cache |
| `MeasurementDiagnostics`, `DiagnosticsPanel` | StreamIntegrity.swift, DiagnosticsView.swift | DEBUG diagnostics and a summary that can be copied |
| `SpectralAccumulator` | AudioProcessingService.swift | Windowing with 50% overlap, sample-level metering and clipping, median and MAD aggregation |
| `AudioProcessingService` | AudioProcessingService.swift | Serial DSP queue, locked snapshot publishing, demo signal generation |
| `SpectrumView`, `SpectrumTrace` | SpectrumView.swift | Result spectrum and the small sound trace on cards |
| `RecordingView`, `LiveDial` | SpectrumView.swift | Live dial, time left, dBFS, dominant frequency |
| `BandComparison`, `ReferenceComparisonCard` | MeasurementDetailView.swift | Band share comparison with three references, and the result card |
| `MeasurementDetailView` | MeasurementDetailView.swift | Measurement details, information buttons, advanced values |

The FFT path is vectorized with vDSP: `vDSP_meanv`, `vDSP_vsadd`, `vDSP_vmul`, `vDSP_fft_zip`, `vDSP_zvmags`, and `vDSP_vsmulD`. The energy sums for the Parseval check use double precision (`vDSP_vspdp`, `vDSP_svesqD`). Shifting the window is a single memory copy.

## Verification

The Swift Testing suites cover 440 Hz and 1,000 Hz tones at 44.1 and 48 kHz (±0.15 bin), the fundamental in motor harmonics, a two-tone centroid (±0.5 Hz), Parseval equality for sine and noise, DC exclusion, log band mapping and the Nyquist limit, flatness of noise and tone, crest factor of square and sine waves, and rejection of NaN, infinite, and negative power. They also cover silence, clipping, missing buffers, a partial final window, overlap that does not depend on buffer boundaries, migration of a Phase 1 store, fingerprint persistence, exclusion of corrupt or incompatible fingerprints, and separation of demo and device data.

End-to-end demo tests (`DemoPipelineTests`) run the production path with measurements shortened to 0.5 s: `DemoAudioSource` → the serial queue of `AudioProcessingService` → `SpectralAccumulator` → `MeasurementCapture` polling → `FanProfile.makeSpectralMeasurement`. The 440 and 1,000 Hz sines give 22 of 22 valid windows and a fingerprint labeled as demo. Noise is accepted, silence is rejected, clipping is rejected before the time is up, and a profile input mismatch closes the source. In tests, the demo produces a fixed 2,048 samples per DSP step (`DemoPacing.samplesPerTick`) and the watchdog clock is frozen (`WatchdogClock.frozen`). The result therefore does not depend on timing, and two runs give exactly the same analysis. The simulator demo in the app runs in real time.

The Phase 2.1 tests (`ReliabilityTests.swift`) cover sampleTime gap, overlap, and duplicate classification, the host-time fallback and its tolerance, recovery after losing sampleTime, rejection without timestamps and its configurable relaxation, independent validation of `AVAudioTime` fields, stopping the ring after a discontinuity, latency measurement, and precedence of the tap rate over the session rate. They also cover unsupported formats, analysis at 44.1 and 48 kHz, a format change during a measurement, the deterministic watchdog clock, evaluation of a Phase 2 fingerprint with its own policy, matching of the stored decision and policy, unknown versions, separation of incompatible fingerprints, cache hits, eviction, updates, and deletion, and performance with 300 records.

Cache measurement (simulator, Debug, 300 records × 5 renders = 1,500 accesses): about 59 ms without the cache (~40 µs per access), 14 ms to fill it, and 8 ms with it (~5 µs per access), or about 7 times faster.

In a Debug build on the simulator, processing and aggregating 480,000 samples (10 s at 48 kHz) took about 0.19 s, or roughly 2% of the input duration. A full 10-second demo measurement gave 467 of 467 valid windows, a dominant frequency of 220 Hz, and −15.3 dBFS RMS. No measurements have been made on a physical device or in a Release build.

The `AVAudioEngine` in `MicrophoneSource` is created lazily. SwiftUI recomputes an `@State` initial value every time the parent view updates, so lazy creation keeps discarded source instances from allocating an audio engine.

The result screen shows spectral flatness below 0.001 as `< 0.001`. For tonal signals the value falls to the order of 10⁻¹¹, which is unreadable as a decimal. The exact value is stored in the fingerprint.

## Remaining limitations

- The validity of `sampleTime` and `hostTime`, the tap buffer size, and host-time drift have not yet been measured on a real iPhone. The diagnostics summary was added for this.
- The host-time fallback cannot catch losses smaller than half a buffer. Only sampleTime verification is exact at the sample level.
- The duplicate buffer limit is 0. If the system keeps sending duplicates, measurements are rejected after two restarts. This needs review with device data.
- If the format changes after a measurement starts, the attempt stops and the measurement starts over. After two restarts the problem is reported.
- The cache key is the JSON data, which is compared on every access (~5 µs). With thousands of records, keys based on row identity could be considered.
- At accessibility text sizes, the pinned bottom bar stops growing at `accessibility1`. Its labels appear at full size in the Large Content Viewer on a long press.
- `.measurement` mode reduces system audio processing, but microphone frequency response varies between devices. dBFS values cannot be compared across devices.

The app compares measurements but gives no anomaly score, “normal” or “faulty” verdict, or diagnosis. That would require field data.
