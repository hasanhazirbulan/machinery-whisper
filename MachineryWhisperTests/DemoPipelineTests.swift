import Foundation
import SwiftData
import Testing
@testable import MyApp

/// End-to-end runs of the production pipeline: DemoAudioSource → AudioProcessingService (serial DSP queue)
/// → SpectralAccumulator → MeasurementCapture polling → FanProfile fingerprint creation.
/// Durations are shortened to 0.5 s (24 000 samples at 48 kHz → 22 overlapping 2048-sample windows).
/// The demo advances a fixed 2048 samples per DSP tick and the watchdog clock is frozen, so results never
/// depend on wall-clock scheduling.
@MainActor
struct DemoPipelineTests {
    private let duration = 0.5
    private let binWidth = 48_000.0 / 2048

    private func capture(_ signal: DemoSignal) -> MeasurementCapture {
        // Frozen watchdog: a slow test host can delay completion but never change the outcome.
        MeasurementCapture(source: DemoAudioSource(signal: signal, pacing: .samplesPerTick(2048)),
                           duration: duration, pollInterval: .milliseconds(5), watchdog: .frozen)
    }

    @Test(arguments: [440.0, 1000.0])
    func sineMeasurementProducesDemoFingerprint(frequency: Double) async throws {
        let capture = capture(.sine(frequency))
        let result = try await capture.record { _ in true }
        let analysis = try #require(result.analysis)

        #expect(result.input.isDemo)
        #expect(result.input.sampleRate == 48_000)
        #expect(result.levels.frames == 24_000)
        #expect(result.duration == duration)
        #expect(analysis.quality.expectedFrames == 22)
        #expect(analysis.quality.validFrames == 22)
        #expect(analysis.quality.droppedSamples == 0)
        #expect(analysis.quality.timestampIntegrity == .generated)
        #expect(abs(analysis.medians.dominantHz - frequency) < 0.15 * binWidth)
        #expect(abs(analysis.medians.rmsDBFS - 20 * log10(0.25 / sqrt(2))) < 0.12)
        #expect(!capture.isRecording)
        #expect(capture.spectrum != nil)
        #expect(capture.diagnostics?.processing.processedSamples == 24_000)
        #expect(capture.diagnostics?.input?.isDemo == true)
        #expect(capture.diagnostics?.outcome == "kabul edildi")

        // The persisted record is labelled as demo and never counts toward device references.
        let container = try ModelContainer(for: FanProfile.self, configurations: .init(isStoredInMemoryOnly: true))
        let profile = FanProfile(name: "Demo fan", speed: "1", position: "Masa")
        container.mainContext.insert(profile)
        let measurement = try profile.makeSpectralMeasurement(from: result)
        container.mainContext.insert(measurement)
        measurement.profile = profile
        try container.mainContext.save()
        #expect(measurement.isDemo)
        #expect(measurement.fingerprint?.input.isDemo == true)
        #expect(measurement.fingerprint?.versions == .current)
        #expect(profile.spectralReferenceCount(isDemo: true) == 1)
        #expect(profile.spectralReferenceCount(isDemo: false) == 0)
    }

    @Test func repeatedRunsAreIdentical() async throws {
        let first = try #require(try await capture(.motor).record { _ in true }.analysis)
        let second = try #require(try await capture(.motor).record { _ in true }.analysis)
        #expect(first == second)
    }

    @Test func broadbandNoiseIsAcceptedAndFlat() async throws {
        let analysis = try #require(try await capture(.noise(seed: 807)).record { _ in true }.analysis)
        #expect(analysis.medians.flatness > 0.43)
        #expect(analysis.quality.validFrames == 22)
    }

    @Test func silenceIsRejected() async {
        let capture = capture(.silence)
        await #expect(throws: CaptureError.silence) { _ = try await capture.record { _ in true } }
        #expect(!capture.isRecording)
        #expect(capture.diagnostics?.rejection == .silence)
    }

    @Test func clippingIsRejectedBeforeTheMeasurementEnds() async {
        let capture = capture(.clipped)
        await #expect(throws: CaptureError.clipping) { _ = try await capture.record { _ in true } }
        // Clipping fails on the first processed block, long before all 24 000 samples are consumed.
        let processed = capture.diagnostics?.processing.processedSamples ?? .max
        #expect(processed <= 2048)
        #expect(!capture.isRecording)
    }

    @Test func profileInputMismatchStopsTheSource() async {
        let capture = capture(.motor)
        await #expect(throws: CaptureError.profileInput) { _ = try await capture.record { _ in false } }
        #expect(!capture.isRecording)
    }
}
