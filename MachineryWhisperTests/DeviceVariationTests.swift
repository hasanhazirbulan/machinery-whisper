import Foundation
import Testing
@testable import MyApp

/// Differences between devices and audio-system hiccups that must not cost the user a measurement.
@MainActor
struct RestartTests {
    private func capture(_ source: FlakySource) -> MeasurementCapture {
        MeasurementCapture(source: source, duration: 0.5, pollInterval: .milliseconds(2), watchdog: .frozen,
                           restartDelay: .zero)
    }

    @Test(arguments: [CaptureError.formatChanged, .discontinuity, .missingBuffers, .timestampUnavailable, .inputChanged])
    func transientFailureWhileRecordingStartsOver(error: CaptureError) async throws {
        let source = FlakySource(pollFailures: [error])
        let capture = capture(source)
        let result = try await capture.record { _ in true }
        // One complete continuous recording, not a stitched one.
        #expect(result.duration == 0.5)
        #expect(result.analysis?.quality.validFrames == 22)
        #expect(capture.restarts == 1)
        #expect(source.starts == 2)
        #expect(source.stops == 2)
        #expect(capture.diagnostics?.completed == true)
        #expect(!capture.isRecording)
    }

    @Test(arguments: [CaptureError.microphone, .microphoneBusy, .sampleRate, .formatChanged])
    func transientStartFailureIsRetried(error: CaptureError) async throws {
        let source = FlakySource(startFailures: [error, error])
        let capture = capture(source)
        _ = try await capture.record { _ in true }
        #expect(source.starts == 3)
        #expect(capture.restarts == 2)
    }

    @Test func persistentFailureIsReportedAfterThreeAttempts() async {
        let source = FlakySource(pollFailures: Array(repeating: .formatChanged, count: 9))
        let capture = capture(source)
        await #expect(throws: CaptureError.formatChanged) { _ = try await capture.record { _ in true } }
        #expect(source.starts == 3)
        #expect(source.stops == 3)
        #expect(!capture.isRecording)
        #expect(capture.diagnostics?.rejection == .formatChanged)
    }

    @Test(arguments: [CaptureError.interrupted, .silence, .clipping, .invalidSamples])
    func otherFailuresAreReportedAtOnce(error: CaptureError) async {
        let source = FlakySource(pollFailures: [error])
        await #expect(throws: error) { _ = try await capture(source).record { _ in true } }
        #expect(source.starts == 1)
    }

    @Test func aNewMeasurementResetsTheRestartCount() async throws {
        let capture = capture(FlakySource(pollFailures: [.discontinuity]))
        _ = try await capture.record { _ in true }
        #expect(capture.restarts == 1)
        _ = try await capture.record { _ in true }
        #expect(capture.restarts == 0)
    }

    @Test func cancellingBetweenAttemptsStops() async {
        let source = FlakySource(startFailures: Array(repeating: .microphone, count: 9))
        let capture = MeasurementCapture(source: source, duration: 0.5, watchdog: .frozen, restartDelay: .seconds(60))
        let task = Task { try await capture.record { _ in true } }
        while source.starts == 0 { await Task.yield() }
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
        #expect(source.starts == 1)
        #expect(!capture.isRecording)
    }

    @Test func aMicrophoneThatDeliversNothingFailsWithoutWaitingForTheFullDuration() async {
        let clock = SteppingClock(step: .seconds(1))
        let source = FlakySource(silentStream: true)
        let capture = MeasurementCapture(source: source, duration: 10, pollInterval: .zero,
                                         watchdog: WatchdogClock { clock.next() }, maximumRestarts: 0)
        await #expect(throws: CaptureError.missingBuffers) { _ = try await capture.record { _ in true } }
        #expect(source.polls == 3)
    }
}

struct QualityPolicyTests {
    private func analyse(_ gain: Float, clicks: Int = 0,
                         policy: MeasurementQualityValidator = .current) throws -> ProcessingSnapshot {
        let processor = try SpectralAccumulator(sampleRate: 48_000, duration: 1, validator: policy)
        var samples = (0..<processor.targetSamples).map { DemoSignal.motor.sample(at: $0, sampleRate: 48_000) * gain }
        for index in 0..<clicks { samples[20_000 + index] = 1 }
        samples.withUnsafeBufferPointer { processor.consume($0) }
        return processor.snapshot()
    }

    @Test func quietFanIsAcceptedAndNearSilenceIsNot() throws {
        // The motor signal has an RMS of about -15 dBFS.
        let quiet = try analyse(0.003)
        #expect(LevelSummary.decibels(quiet.levels.rms) < -60)
        #expect(quiet.analysis != nil)
        #expect(try analyse(0.003, policy: .phase21).failure == .silence)
        #expect(try analyse(0.0005).failure == .silence)
        #expect(try analyse(0).failure == .silence)
    }

    @Test func quietSoundKeepsItsSpectrum() throws {
        let loud = try #require(try analyse(1).analysis), quiet = try #require(try analyse(0.003).analysis)
        for (a, b) in zip(loud.medianBandShares, quiet.medianBandShares) { #expect(abs(a - b) < 1e-4) }
    }

    @Test func aShortKnockPassesAndSustainedClippingDoesNot() throws {
        let clean = try #require(try analyse(1).analysis), knocked = try #require(try analyse(1, clicks: 20).analysis)
        #expect(knocked.quality.clippedSamples == 20)
        for (a, b) in zip(clean.medianBandShares, knocked.medianBandShares) { #expect(abs(a - b) < 0.005) }
        #expect(try analyse(1, clicks: 20, policy: .phase21).failure == .clipping)
        #expect(try analyse(1, clicks: 200).failure == .clipping)
    }

    /// Policies as JSON written by build 3 and earlier: decoding must still give the registered policy.
    @Test func olderStoredPoliciesStayValid() throws {
        let json = """
        {"version":2,"silenceDBFS":-60,"clippingAmplitude":0.999,"maximumSilentFraction":0.2,"minimumValidFraction":0.8,\
        "minimumValidFrames":8,"maximumDuplicateBuffers":0,"requiresVerifiedTimestamps":true}
        """
        let stored = try JSONDecoder().decode(MeasurementQualityValidator.self, from: Data(json.utf8))
        #expect(stored == MeasurementQualityValidator.policy(version: 2))
        #expect(MeasurementQualityValidator.policy(version: 3) == .current)
    }

    @Test func timestampRoundingIsNotLostAudio() {
        var tracker = StreamContinuityTracker(sampleRate: 48_000)
        #expect(tracker.evaluate(.init(sampleTime: 0, hostTime: nil), count: 1_024) == .accept(nil))
        #expect(tracker.evaluate(.init(sampleTime: 1_025, hostTime: nil), count: 1_024) == .accept(.sampleTime))
        #expect(tracker.evaluate(.init(sampleTime: 2_048, hostTime: nil), count: 1_024) == .accept(.sampleTime))
        #expect(tracker.evaluate(.init(sampleTime: 3_082, hostTime: nil), count: 1_024) == .gap(samples: 10))
    }
}

private final class SteppingClock: @unchecked Sendable {
    private let lock = NSLock()
    private let step: Duration
    private var current = Duration.zero

    init(step: Duration) { self.step = step }

    func next() -> Duration { lock.withLock { defer { current += step }; return current } }
}

/// Runs the demo signal through the production pipeline, failing the scripted attempts first.
@MainActor
private final class FlakySource: MeasurementSource {
    private let demo = DemoAudioSource(signal: .motor, pacing: .samplesPerTick(2_048))
    private var startFailures: [CaptureError]
    private var pollFailures: [CaptureError]
    private let silentStream: Bool
    private(set) var starts = 0
    private(set) var stops = 0
    private(set) var polls = 0

    init(startFailures: [CaptureError] = [], pollFailures: [CaptureError] = [], silentStream: Bool = false) {
        self.startFailures = startFailures
        self.pollFailures = pollFailures
        self.silentStream = silentStream
    }

    func requestPermission() async -> Bool { true }

    func start(duration: Double) throws -> AudioInput {
        starts += 1
        if !startFailures.isEmpty { throw startFailures.removeFirst() }
        return try demo.start(duration: duration)
    }

    func snapshot() throws -> LevelSummary { try processingSnapshot().levels }

    func processingSnapshot() throws -> ProcessingSnapshot {
        polls += 1
        if silentStream { return ProcessingSnapshot(expectsSpectrum: true) }
        if !pollFailures.isEmpty { throw pollFailures.removeFirst() }
        return try demo.processingSnapshot()
    }

    func stop() {
        stops += 1
        demo.stop()
    }
}
