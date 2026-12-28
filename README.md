<p align="center">
  <img src="docs/media/icon.png" width="112" alt="Machinery Whisper app icon">
</p>

<h1 align="center">Machinery Whisper</h1>

<p align="center"><strong>Hear what changed in your fan.</strong><br>An iPhone and iPad app that compares a fan’s sound with its own earlier measurements.</p>

After you clean a fan, service it, or replace a part, it may sound different. Machinery Whisper shows which part of the sound changed. Take three short references, measure again later, and the app names the frequency ranges that gained or lost the most.

<p align="center">
  <img src="docs/media/home.png" width="24%" alt="Home screen listing fans with their sound traces and latest change">
  <img src="docs/media/live.png" width="24%" alt="Live measurement with a radial spectrum around the dial and a countdown">
  <img src="docs/media/result.png" width="24%" alt="Result screen naming the frequency range that changed most">
  <img src="docs/media/profile.png" width="24%" alt="Fan profile with instructions and measurement history">
</p>

<p align="center"><sub>Screens show the simulator’s generated sample sound.</sub></p>

## How it works

1. **Save the fan.** Note its speed setting and where the phone sits.
2. **Take three references.** Each one lasts 10 seconds, under the same conditions.
3. **Measure again.** The result opens with the frequency range that changed most, then the other changes and a chart.

## Features

| Feature | Details |
| --- | --- |
| Live measurement | A dial draws the spectrum as it is measured, with the time left, signal level, and dominant frequency. |
| Comparison | The median of three references is compared with the new measurement across 32 frequency bands. |
| Quality checks | Silent, heavily clipped, or interrupted measurements are rejected with a reason and never saved. Quiet ones carry a notice. |
| History | Each fan keeps its measurements, with a small sound trace per entry. |
| Accessibility | Dynamic Type, VoiceOver labels, an audio-graph description of the comparison chart, and Reduce Motion support. |

The app does not diagnose faults and gives no “normal” or “faulty” verdict. Phone position, background noise, and fan speed all affect the result. Do not use it for safety decisions.

## Architecture

```mermaid
flowchart LR
    M["MicrophoneSource<br>AVAudioEngine"] --> P["PCMBuffer<br>ring buffer, continuity checks"]
    P --> S["AudioProcessingService<br>serial DSP queue"]
    S --> A["SpectralAccumulator<br>FFT, 32 log bands"]
    A --> Q{"Quality<br>validator"}
    Q -->|accepted| F["AcousticFingerprint<br>SwiftData"]
    Q -->|rejected| R["Reason shown,<br>nothing saved"]
    F --> C["BandComparison"]
    C --> U["SwiftUI result"]
    S -.->|live snapshot| U
```

- **Signal path.** 2,048-sample Hann windows with 50% overlap, processed with Accelerate at the input’s own sample rate. Band shares cover 80 Hz to 8 kHz.
- **Stream integrity.** Audio timestamps are checked on every buffer. A gap, overlap, or format change discards the attempt, and the measurement starts over by itself up to twice.
- **Fingerprints.** Only a versioned numeric summary is stored. Measurements are compared only when the version, sample rate, input, and speed match.
- **Simulator.** A deterministic generated signal replaces the microphone and goes through the same pipeline.

The formulas, thresholds, and known limits are in the [technical notes](MachineryWhisper/MWKit/Docs/DSP.md).

## Privacy

Audio is processed in memory on the device and is never recorded. The app has no account, ads, analytics, network code, or third-party dependencies.

[Privacy policy](https://hasanhazirbulan.github.io/machinery-whisper-site/privacy.html) · [Support](https://hasanhazirbulan.github.io/machinery-whisper-site/support.html)

## Run locally

You need Xcode 27.3 or newer, because the project uses the newer `project.xcproj` format. The deployment target is iOS 17.

1. Open `MachineryWhisper.xcodeproj` and select the **Machinery Whisper** scheme.
2. Run it on an iPhone or iPad simulator to use the generated sample sound.
3. To measure a real fan, choose your own development team and run it on a device.

**Product → Test** runs the Swift Testing suites for signal processing, stream integrity, quality rules, storage, and comparison.

## Project layout

| Path | Contents |
| --- | --- |
| [MachineryWhisper](MachineryWhisper/) | App source: SwiftUI screens, audio capture, signal processing, and storage |
| [MachineryWhisper/MWKit](MachineryWhisper/MWKit/) | Colors, icon, measurement dial, and design notes |
| [MachineryWhisperTests](MachineryWhisperTests/) | Unit and pipeline tests |
| [AppStore](AppStore/) | Store text, screenshots, and the source of the support pages |

## Status

Version 1.0 is in internal TestFlight testing and is not on the App Store yet. The quality thresholds are provisional until they are checked against real fans on physical devices.

## License

Copyright © 2026 Hasan Hazırbulan. All rights reserved. The source is public to read; see [LICENSE](LICENSE) before reusing any part of it.
