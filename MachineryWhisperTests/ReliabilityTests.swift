import AVFoundation
import Foundation
import SwiftData
import Testing
@testable import MyApp

/// 1 tick = 1 µs, so host times in tests are exact and machine-independent.
private let microsecondClock = HostClock(secondsPerTick: 1e-6)

private func ticks(_ samples: Int, rate: Double = 48_000) -> UInt64 {
    UInt64((Double(samples) / rate * 1_000_000).rounded())
}

// MARK: - Timestamps

struct TimestampContinuityTests {
    @Test func sampleTimeAcceptsContinuityAndClassifiesGapOverlapDuplicate() {
        var tracker = StreamContinuityTracker(sampleRate: 48_000, clock: microsecondClock)
        #expect(tracker.evaluate(.init(sampleTime: 1_000, hostTime: nil), count: 512) == .accept(nil))
        #expect(tracker.evaluate(.init(sampleTime: 1_512, hostTime: nil), count: 512) == .accept(.sampleTime))
        // Exact repeat of the previous buffer.
        #expect(tracker.evaluate(.init(sampleTime: 1_512, hostTime: nil), count: 512) == .duplicate)
        // 100 samples missing.
        #expect(tracker.evaluate(.init(sampleTime: 2_124, hostTime: nil), count: 512) == .gap(samples: 100))
        // Starts inside already-received audio.
        #expect(tracker.evaluate(.init(sampleTime: 2_000, hostTime: nil), count: 512) == .overlap)
        // Rejected buffers do not move the expectation.
        #expect(tracker.evaluate(.init(sampleTime: 2_024, hostTime: nil), count: 512) == .accept(.sampleTime))
    }

    @Test func hostTimeFallbackUsesCumulativeFrameAccounting() {
        var tracker = StreamContinuityTracker(sampleRate: 48_000, clock: microsecondClock)
        let buffer = 4_800 // 100 ms
        #expect(tracker.evaluate(.init(sampleTime: nil, hostTime: 0), count: buffer) == .accept(nil))
        #expect(tracker.evaluate(.init(sampleTime: nil, hostTime: ticks(buffer)), count: buffer) == .accept(.hostTime))
        // 3 ms of scheduling jitter stays inside the half-buffer tolerance.
        #expect(tracker.evaluate(.init(sampleTime: nil, hostTime: ticks(2 * buffer) + 3_000), count: buffer) == .accept(.hostTime))
        // One whole buffer (100 ms) is missing.
        #expect(tracker.evaluate(.init(sampleTime: nil, hostTime: ticks(4 * buffer)), count: buffer) == .gap(samples: buffer))
        // A buffer that claims to start 80 ms early overlaps received audio.
        #expect(tracker.evaluate(.init(sampleTime: nil, hostTime: ticks(3 * buffer) - 80_000), count: buffer) == .overlap)
        // Same host time and length as the last accepted buffer is a duplicate.
        #expect(tracker.evaluate(.init(sampleTime: nil, hostTime: ticks(2 * buffer) + 3_000), count: buffer) == .duplicate)
    }

    @Test func invalidSampleTimeFallsBackToHostTimeAndThenRecovers() {
        var tracker = StreamContinuityTracker(sampleRate: 48_000, clock: microsecondClock)
        #expect(tracker.evaluate(.init(sampleTime: 0, hostTime: 0), count: 1_024) == .accept(nil))
        // Sample time invalid for one buffer: verified by host time.
        #expect(tracker.evaluate(.init(sampleTime: nil, hostTime: ticks(1_024)), count: 1_024) == .accept(.hostTime))
        // Sample time returns: the expectation was carried forward through the host-verified buffer.
        #expect(tracker.evaluate(.init(sampleTime: 2_048, hostTime: ticks(2_048)), count: 1_024) == .accept(.sampleTime))
    }

    @Test func missingTimestampsAreUnverifiedNeverSilentlyAccepted() {
        var tracker = StreamContinuityTracker(sampleRate: 48_000, clock: microsecondClock)
        #expect(tracker.evaluate(.init(sampleTime: nil, hostTime: nil), count: 1_024) == .accept(nil))
        #expect(tracker.evaluate(.init(sampleTime: nil, hostTime: nil), count: 1_024) == .accept(.unverified))

        let ring = PCMBuffer(capacity: 8_192, target: 4_096, clock: microsecondClock)
        let block = [Float](repeating: 0.1, count: 1_024)
        block.withUnsafeBufferPointer { samples in
            for _ in 0..<2 { ring.write(samples.baseAddress!, count: 1_024, timestamp: .init(), arrival: 0) }
        }
        var scratch = [Float](repeating: 0, count: 4_096)
        let report = ring.read(into: &scratch, now: 0).report
        #expect(report.integrity == .unverified)
        #expect(report.unverifiedTransitions == 1)
        #expect(report.buffersWithoutSampleTime == 2)
        #expect(report.buffersWithoutHostTime == 2)
        #expect(MeasurementQualityValidator.current.streamFailure(report) == .timestampUnavailable)
    }

    @Test func avAudioTimeFieldsAreValidatedIndependently() {
        let sampleOnly = AudioTimestamp(AVAudioTime(sampleTime: 4_096, atRate: 48_000), formatSampleRate: 48_000)
        #expect(sampleOnly == AudioTimestamp(sampleTime: 4_096, hostTime: nil))
        let hostOnly = AudioTimestamp(AVAudioTime(hostTime: 123_456), formatSampleRate: 48_000)
        #expect(hostOnly == AudioTimestamp(sampleTime: nil, hostTime: 123_456))
        // A sample time on a different rate's timeline cannot be compared with frame counts.
        let otherRate = AudioTimestamp(AVAudioTime(hostTime: 99, sampleTime: 10, atRate: 44_100), formatSampleRate: 48_000)
        #expect(otherRate == AudioTimestamp(sampleTime: nil, hostTime: 99))
        let both = AudioTimestamp(AVAudioTime(hostTime: 99, sampleTime: 10, atRate: 44_100), formatSampleRate: 44_100)
        #expect(both == AudioTimestamp(sampleTime: 10, hostTime: 99))
    }

    @Test func ringReportsDuplicatesGapsAndStopsAfterADiscontinuity() {
        let ring = PCMBuffer(capacity: 8_192, target: 8_192, clock: microsecondClock)
        let block = [Float](repeating: 0.1, count: 1_024)
        var scratch = [Float](repeating: 0, count: 8_192)
        block.withUnsafeBufferPointer { samples in
            let base = samples.baseAddress!
            ring.write(base, count: 1_024, timestamp: .init(sampleTime: 0, hostTime: nil), arrival: 0)
            ring.write(base, count: 1_024, timestamp: .init(sampleTime: 0, hostTime: nil), arrival: 0)
            ring.write(base, count: 1_024, timestamp: .init(sampleTime: 1_024, hostTime: nil), arrival: 0)
        }
        var read = ring.read(into: &scratch, now: 0)
        #expect(read.count == 2_048)
        #expect(read.report.duplicateBuffers == 1)
        #expect(read.report.discontinuities == 0)
        #expect(MeasurementQualityValidator.current.streamFailure(read.report) == .discontinuity)

        block.withUnsafeBufferPointer { samples in
            let base = samples.baseAddress!
            ring.write(base, count: 1_024, timestamp: .init(sampleTime: 4_096, hostTime: nil), arrival: 0)
            // Refused: integrity is already broken.
            ring.write(base, count: 1_024, timestamp: .init(sampleTime: 5_120, hostTime: nil), arrival: 0)
        }
        read = ring.read(into: &scratch, now: 0)
        #expect(read.count == 0)
        #expect(read.report.discontinuities == 1)
        #expect(read.report.droppedSamples == 2_048)
    }

    @Test func latencyIsMeasuredFromArrivalOfTheOldestPendingSample() {
        let ring = PCMBuffer(capacity: 8_192, target: 8_192, clock: microsecondClock)
        let block = [Float](repeating: 0.1, count: 1_024)
        block.withUnsafeBufferPointer { samples in
            ring.write(samples.baseAddress!, count: 1_024, timestamp: .init(sampleTime: 0, hostTime: nil), arrival: 1_000)
            ring.write(samples.baseAddress!, count: 1_024, timestamp: .init(sampleTime: 1_024, hostTime: nil), arrival: 9_000)
        }
        var scratch = [Float](repeating: 0, count: 4_096)
        let latency = ring.read(into: &scratch, now: 13_000).latencySeconds
        #expect(latency != nil)
        #expect(abs((latency ?? -1) - 0.012) < 1e-9)
    }

    @Test func hostTimeVerifiedLiveStreamProducesAnAcceptedAnalysis() throws {
        let analysis = try liveAnalysis(timestamp: { index in .init(sampleTime: nil, hostTime: ticks(index * 1_024)) })
        let accepted = try #require(analysis.analysis)
        #expect(accepted.quality.timestampIntegrity == .hostTime)
        #expect(accepted.quality.discontinuities == 0)

        // Without any timestamps the default policy rejects, and the threshold is configurable.
        let unverified = try liveAnalysis(timestamp: { _ in .init() })
        #expect(unverified.failure == .timestampUnavailable)
        var relaxed = MeasurementQualityValidator.current
        relaxed.requiresVerifiedTimestamps = false
        let tolerated = try liveAnalysis(timestamp: { _ in .init() }, validator: relaxed)
        #expect(tolerated.analysis?.quality.timestampIntegrity == .unverified)
    }

    private func liveAnalysis(timestamp: (Int) -> AudioTimestamp,
                              validator: MeasurementQualityValidator = .current) throws -> ProcessingSnapshot {
        let processor = try SpectralAccumulator(sampleRate: 48_000, duration: 0.5, validator: validator)
        let ring = PCMBuffer(capacity: 32_768, target: processor.targetSamples, clock: microsecondClock)
        for index in 0..<24 {
            let block = (0..<1_024).map { DemoSignal.sine(1_000).sample(at: index * 1_024 + $0, sampleRate: 48_000) }
            block.withUnsafeBufferPointer { samples in
                ring.write(samples.baseAddress!, count: 1_024, timestamp: timestamp(index), arrival: 0)
            }
        }
        var scratch = [Float](repeating: 0, count: 32_768)
        let read = ring.read(into: &scratch, now: 0)
        scratch.withUnsafeBufferPointer { processor.consume(UnsafeBufferPointer(rebasing: $0[0..<read.count])) }
        return processor.snapshot(stream: read.report)
    }
}

// MARK: - Sample rate and format

struct SampleRateTests {
    @Test func tapFormatIsAuthoritativeOverTheSessionRate() throws {
        let format = try ProcessingFormat.resolve(formatSampleRate: 44_100, sessionSampleRate: 48_000, channelCount: 1,
                                                  isFloat32: true, isInterleaved: false)
        #expect(format.sampleRate == 44_100)
        #expect(format.sessionRateDiffers)
        let same = try ProcessingFormat.resolve(formatSampleRate: 48_000, sessionSampleRate: 48_000, channelCount: 2,
                                                isFloat32: true, isInterleaved: false)
        #expect(!same.sessionRateDiffers)
    }

    @Test func unsupportedFormatsAreRejected() {
        #expect(throws: CaptureError.sampleRate) {
            try ProcessingFormat.resolve(formatSampleRate: 16_000, sessionSampleRate: 16_000, channelCount: 1,
                                         isFloat32: true, isInterleaved: false)
        }
        #expect(throws: CaptureError.sampleRate) {
            try ProcessingFormat.resolve(formatSampleRate: .nan, sessionSampleRate: 48_000, channelCount: 1,
                                         isFloat32: true, isInterleaved: false)
        }
        #expect(throws: CaptureError.inputFormat) {
            try ProcessingFormat.resolve(formatSampleRate: 48_000, sessionSampleRate: 48_000, channelCount: 1,
                                         isFloat32: false, isInterleaved: false)
        }
        #expect(throws: CaptureError.inputFormat) {
            try ProcessingFormat.resolve(formatSampleRate: 48_000, sessionSampleRate: 48_000, channelCount: 2,
                                         isFloat32: true, isInterleaved: true)
        }
    }

    /// Labelling 44.1 kHz PCM as 48 kHz would report 1000 Hz as ≈1088 Hz. Analysing at the delivered rate does not.
    @Test(arguments: [44_100.0, 48_000.0])
    func analysisUsesTheDeliveredRate(rate: Double) throws {
        let processor = try SpectralAccumulator(sampleRate: rate, duration: 0.5)
        let samples = (0..<processor.targetSamples).map { DemoSignal.sine(1_000).sample(at: $0, sampleRate: rate) }
        samples.withUnsafeBufferPointer { processor.consume($0) }
        let analysis = try #require(processor.snapshot().analysis)
        #expect(abs(analysis.medians.dominantHz - 1_000) < 0.15 * rate / 2048)
        #expect(analysis.configuration.upperHz == 8_000)
    }

    @Test func formatChangeAbortsTheStream() throws {
        let processor = try SpectralAccumulator(sampleRate: 48_000, duration: 0.5)
        let ring = PCMBuffer(capacity: 8_192, target: processor.targetSamples, clock: microsecondClock)
        ring.markFormatChanged()
        let block = [Float](repeating: 0.1, count: 1_024)
        block.withUnsafeBufferPointer {
            ring.write($0.baseAddress!, count: 1_024, timestamp: .init(sampleTime: 0, hostTime: nil), arrival: 0)
        }
        var scratch = [Float](repeating: 0, count: 4_096)
        let read = ring.read(into: &scratch, now: 0)
        #expect(read.count == 0)
        #expect(processor.snapshot(stream: read.report).failure == .formatChanged)
    }

    @Test @MainActor func midRecordingFormatChangeStopsTheCapture() async {
        let source = ScriptedSource(failure: .formatChanged, afterPolls: 3)
        let capture = MeasurementCapture(source: source, duration: 1, pollInterval: .zero, watchdog: .frozen,
                                         maximumRestarts: 0)
        await #expect(throws: CaptureError.formatChanged) { _ = try await capture.record { _ in true } }
        #expect(source.stopCount == 1)
        #expect(!capture.isRecording)
        #expect(capture.diagnostics?.rejection == .formatChanged)
        #expect(capture.diagnostics?.processing.processedSamples == 3 * 4_800)
    }

    /// A stalled source (no new audio) is failed by the watchdog once `duration + 2 s` have passed on its clock.
    @Test @MainActor func watchdogFailsAStalledCaptureDeterministically() async {
        let elapsed = ManualElapsed()
        let source = ScriptedSource(failure: .formatChanged, afterPolls: .max, onPoll: { polls in
            if polls == 5 { elapsed.advance(to: .seconds(3)) }
        })
        let capture = MeasurementCapture(source: source, duration: 1, pollInterval: .zero,
                                         watchdog: WatchdogClock { elapsed.value }, maximumRestarts: 0)
        await #expect(throws: CaptureError.missingBuffers) { _ = try await capture.record { _ in true } }
        #expect(source.polls == 5)
        #expect(source.stopCount == 1)
    }

    @Test @MainActor func unsupportedDeviceRateCannotBecomeAFingerprint() throws {
        let container = try ModelContainer(for: FanProfile.self, configurations: .init(isStoredInMemoryOnly: true))
        let profile = FanProfile(name: "Fan", speed: "1", position: "Desk")
        container.mainContext.insert(profile)
        let result = try Fixtures.result()
        let device = CaptureResult(input: .init(id: "mic", name: "Microphone", sampleRate: 22_050, channels: 1, isDemo: false),
                                   levels: result.levels, duration: result.duration, analysis: result.analysis)
        #expect(throws: CaptureError.sampleRate) { try profile.makeSpectralMeasurement(from: device) }
    }
}

private final class ManualElapsed: @unchecked Sendable {
    private let lock = NSLock()
    private var current = Duration.zero

    var value: Duration { lock.withLock { current } }

    func advance(to value: Duration) { lock.withLock { current = value } }
}

/// Streams 4800 samples per poll at 48 kHz (capped at 1 s), then reports a failure.
@MainActor
private final class ScriptedSource: MeasurementSource {
    private let failure: CaptureError
    private let afterPolls: Int
    private let onPoll: (Int) -> Void
    private(set) var polls = 0
    private(set) var stopCount = 0

    init(failure: CaptureError, afterPolls: Int, onPoll: @escaping (Int) -> Void = { _ in }) {
        self.failure = failure
        self.afterPolls = afterPolls
        self.onPoll = onPoll
    }

    func requestPermission() async -> Bool { true }

    func start(duration: Double) throws -> AudioInput {
        AudioInput(id: "scripted", name: "Test", sampleRate: 48_000, channels: 1, isDemo: true)
    }

    func snapshot() throws -> LevelSummary { try processingSnapshot().levels }

    func processingSnapshot() throws -> ProcessingSnapshot {
        polls += 1
        onPoll(polls)
        var snapshot = ProcessingSnapshot(expectsSpectrum: true)
        // Stalls below 48 000 samples, so the capture never completes on its own.
        let processed = min(min(polls, afterPolls) * 4_800, 43_200)
        snapshot.levels.frames = processed
        snapshot.diagnostics.processedSamples = processed
        if polls > afterPolls { snapshot.failure = failure }
        return snapshot
    }

    func stop() { stopCount += 1 }
}

// MARK: - Versions and historical quality

@MainActor
struct VersioningTests {
    @Test func phase2FingerprintIsJudgedByItsOwnPolicyNotTheCurrentOne() throws {
        let container = try ModelContainer(for: FanProfile.self, configurations: .init(isStoredInMemoryOnly: true))
        let profile = FanProfile(name: "Fan", speed: "1", position: "Desk")
        container.mainContext.insert(profile)
        let result = try Fixtures.result()
        let analysis = try #require(result.analysis)
        // Phase 2 stored no stream-integrity fields and no versions.
        var quality = analysis.quality
        quality.timestampIntegrity = nil
        quality.discontinuities = nil
        quality.duplicateBuffers = nil
        let legacyAnalysis = Fixtures.analysis(analysis, quality: quality)
        #expect(throws: CaptureError.timestampUnavailable) { try MeasurementQualityValidator.current.validate(quality) }

        let measurement = LevelMeasurement(result: result, isReference: true)
        let legacy = AcousticFingerprint(id: UUID(), timestamp: measurement.date, input: result.input, machineName: "Fan",
                                         operatingSpeed: "1", duration: 10, version: "spectrum-v1", analysis: legacyAnalysis)
        measurement.fingerprintData = try JSONEncoder().encode(legacy)
        measurement.analysisVersion = "spectrum-v1"
        container.mainContext.insert(measurement)
        measurement.profile = profile
        try container.mainContext.save()

        let read = try #require(measurement.fingerprint)
        #expect(read.resolvedVersions == .phase2)
        #expect(read.qualityDecision == nil)
        #expect(profile.spectralReferenceCount(isDemo: true) == 1)
        // A new Phase 2.1 measurement in the same series stays comparable with it.
        let current = try profile.makeSpectralMeasurement(from: result)
        let currentFingerprint = try #require(current.fingerprint)
        #expect(currentFingerprint.isComparable(with: read))
        #expect(current.isReference)
    }

    @Test func storedDecisionUnderAnOlderPolicyRemainsValid() throws {
        let analysis = try #require(try Fixtures.result().analysis)
        var quality = analysis.quality
        quality.timestampIntegrity = nil
        let fingerprint = Fixtures.fingerprint(analysis: Fixtures.analysis(analysis, quality: quality),
                                               versions: .init(schema: 2, features: 1, fft: 1, quality: 1),
                                               decision: .init(accepted: true, policy: .phase2))
        #expect(fingerprint.isConsistent)
        // The same quality under the current policy's version would be rejected.
        let current = Fixtures.fingerprint(analysis: Fixtures.analysis(analysis, quality: quality),
                                           versions: .current, decision: .init(accepted: true, policy: .current))
        #expect(!current.isConsistent)
    }

    @Test func decisionsMustMatchTheRegisteredPolicy() throws {
        let analysis = try #require(try Fixtures.result().analysis)
        var altered = MeasurementQualityValidator.current
        altered.silenceDBFS = -70
        #expect(!Fixtures.fingerprint(analysis: analysis, versions: .current,
                                      decision: .init(accepted: true, policy: altered)).isConsistent)
        #expect(!Fixtures.fingerprint(analysis: analysis, versions: .current,
                                      decision: .init(accepted: false, policy: .current, rejection: .silence)).isConsistent)
        #expect(!Fixtures.fingerprint(analysis: analysis, versions: .current, decision: nil).isConsistent)
        #expect(Fixtures.fingerprint(analysis: analysis, versions: .current,
                                     decision: .init(accepted: true, policy: .current)).isConsistent)
    }

    @Test func unknownVersionsAreNotReadButStayInHistory() throws {
        let container = try ModelContainer(for: FanProfile.self, configurations: .init(isStoredInMemoryOnly: true))
        let profile = FanProfile(name: "Fan", speed: "1", position: "Desk")
        container.mainContext.insert(profile)
        let analysis = try #require(try Fixtures.result().analysis)
        for versions in [AnalysisVersions(schema: 2, features: 2, fft: 1, quality: 2),
                         AnalysisVersions(schema: 2, features: 1, fft: 9, quality: 2),
                         AnalysisVersions(schema: 2, features: 1, fft: 1, quality: 7),
                         AnalysisVersions(schema: 3, features: 1, fft: 1, quality: 2)] {
            let fingerprint = Fixtures.fingerprint(analysis: analysis, versions: versions,
                                                   decision: .init(accepted: true, policy: .current))
            #expect(!fingerprint.isConsistent)
            let measurement = LevelMeasurement(result: try Fixtures.result(), isReference: true)
            measurement.fingerprintData = try JSONEncoder().encode(fingerprint)
            measurement.analysisVersion = SpectralAnalysis.version
            container.mainContext.insert(measurement)
            measurement.profile = profile
        }
        try container.mainContext.save()
        #expect(profile.spectralReferenceCount(isDemo: true) == 0)
        #expect(profile.history.count == 4)
    }

    @Test func incompatibleFingerprintsAreNeverComparedTogether() throws {
        let container = try ModelContainer(for: FanProfile.self, configurations: .init(isStoredInMemoryOnly: true))
        let profile = FanProfile(name: "Fan", speed: "1", position: "Desk")
        container.mainContext.insert(profile)
        let first = try profile.makeSpectralMeasurement(from: Fixtures.result())
        container.mainContext.insert(first)
        first.profile = profile
        let second = try profile.makeSpectralMeasurement(from: Fixtures.result())
        container.mainContext.insert(second)
        second.profile = profile
        try container.mainContext.save()
        let a = try #require(first.fingerprint)
        let b = try #require(second.fingerprint)
        #expect(a.isComparable(with: b))
        #expect(profile.comparableReferences(to: a).map(\.id) == [b.id])

        // Same features, different sample rate → different FFT bin layout → not comparable.
        let other = try Fixtures.result(sampleRate: 44_100)
        let otherAnalysis = try #require(other.analysis)
        let foreign = AcousticFingerprint(id: UUID(), timestamp: .now, input: other.input, machineName: "Fan",
                                          operatingSpeed: "1", duration: 10, version: SpectralAnalysis.version,
                                          analysis: otherAnalysis, versions: .current,
                                          qualityDecision: .init(accepted: true, policy: .current))
        #expect(foreign.isConsistent)
        #expect(!foreign.isComparable(with: a))
        #expect(profile.comparableReferences(to: foreign).isEmpty)
        // A different operating speed is a different series.
        let otherSpeed = AcousticFingerprint(id: UUID(), timestamp: .now, input: a.input, machineName: "Fan",
                                             operatingSpeed: "3", duration: 10, version: a.version,
                                             analysis: a.analysis, versions: a.versions, qualityDecision: a.qualityDecision)
        #expect(!otherSpeed.isComparable(with: a))
    }
}

// MARK: - Cache

@MainActor
struct FingerprintCacheTests {
    @Test func decodesOnceAndIsContentAddressed() throws {
        let cache = FingerprintCache(capacity: 8)
        let fingerprint = try Fixtures.currentFingerprint()
        let data = try JSONEncoder().encode(fingerprint)
        #expect(cache.fingerprint(for: data) == fingerprint)
        #expect(cache.fingerprint(for: data) == fingerprint)
        #expect(cache.statistics.decodes == 1)
        #expect(cache.statistics.hits == 1)
        // An updated payload is a different key: never a stale value.
        let renamed = AcousticFingerprint(id: fingerprint.id, timestamp: fingerprint.timestamp, input: fingerprint.input,
                                          machineName: "New name", operatingSpeed: fingerprint.operatingSpeed,
                                          duration: fingerprint.duration, version: fingerprint.version,
                                          analysis: fingerprint.analysis, versions: fingerprint.versions,
                                          qualityDecision: fingerprint.qualityDecision)
        #expect(cache.fingerprint(for: try JSONEncoder().encode(renamed))?.machineName == "New name")
        #expect(cache.statistics.decodes == 2)
        // Corrupt payloads are cached as failures, too.
        #expect(cache.fingerprint(for: Data("{}".utf8)) == nil)
        #expect(cache.fingerprint(for: Data("{}".utf8)) == nil)
        #expect(cache.statistics.decodes == 3)
    }

    @Test func evictsLeastRecentlyUsedBeyondCapacity() throws {
        let cache = FingerprintCache(capacity: 2)
        let payloads = try (0..<3).map { _ in try JSONEncoder().encode(Fixtures.currentFingerprint()) }
        _ = cache.fingerprint(for: payloads[0])
        _ = cache.fingerprint(for: payloads[1])
        _ = cache.fingerprint(for: payloads[0])
        _ = cache.fingerprint(for: payloads[2]) // evicts payloads[1]
        #expect(cache.statistics.count == 2)
        #expect(cache.statistics.evictions == 1)
        _ = cache.fingerprint(for: payloads[0])
        #expect(cache.statistics.decodes == 3)
        _ = cache.fingerprint(for: payloads[1])
        #expect(cache.statistics.decodes == 4)
    }

    @Test func rowUpdatesAndDeletionAreReflectedImmediately() throws {
        let container = try ModelContainer(for: FanProfile.self, configurations: .init(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let profile = FanProfile(name: "Fan", speed: "1", position: "Desk")
        context.insert(profile)
        let measurement = try profile.makeSpectralMeasurement(from: Fixtures.result())
        context.insert(measurement)
        measurement.profile = profile
        try context.save()
        #expect(profile.spectralReferenceCount(isDemo: true) == 1)

        // Row metadata change: checked on every access, not cached.
        measurement.inputID = "other"
        #expect(measurement.fingerprint == nil)
        #expect(profile.spectralReferenceCount(isDemo: true) == 0)
        measurement.inputID = "demo"
        #expect(profile.spectralReferenceCount(isDemo: true) == 1)

        // Payload change.
        measurement.fingerprintData = Data("[]".utf8)
        #expect(profile.spectralReferenceCount(isDemo: true) == 0)

        // Deletion.
        let second = try profile.makeSpectralMeasurement(from: Fixtures.result())
        context.insert(second)
        second.profile = profile
        try context.save()
        #expect(profile.spectralReferenceCount(isDemo: true) == 1)
        context.delete(second)
        try context.save()
        #expect(profile.spectralReferenceCount(isDemo: true) == 0)
        #expect(!profile.measurements.contains { $0.persistentModelID == second.persistentModelID })
    }

    /// Generates 300 historical rows and compares the Phase 2 access pattern (decode on every access)
    /// with the cached path. A ProfileView render reads every fingerprint about five times.
    @Test func cachedRenderingAvoidsRepeatedDecoding() throws {
        let fingerprint = try Fixtures.currentFingerprint()
        let payloads = try (0..<300).map { _ in
            try JSONEncoder().encode(AcousticFingerprint(
                id: UUID(), timestamp: fingerprint.timestamp, input: fingerprint.input,
                machineName: fingerprint.machineName, operatingSpeed: fingerprint.operatingSpeed,
                duration: fingerprint.duration, version: fingerprint.version, analysis: fingerprint.analysis,
                versions: fingerprint.versions, qualityDecision: fingerprint.qualityDecision))
        }
        let renders = 5
        let clock = ContinuousClock()

        let uncached = clock.measure {
            for _ in 0..<renders {
                for data in payloads {
                    _ = (try? JSONDecoder().decode(AcousticFingerprint.self, from: data)).flatMap { $0.isConsistent ? $0 : nil }
                }
            }
        }
        let cache = FingerprintCache(capacity: 512)
        let cold = clock.measure { for data in payloads { _ = cache.fingerprint(for: data) } }
        let warm = clock.measure {
            for _ in 0..<renders {
                for data in payloads { _ = cache.fingerprint(for: data) }
            }
        }
        print("Fingerprint access, 300 records × \(renders) renders: uncached \(uncached), cache fill \(cold), cached \(warm)")
        #expect(cache.statistics.decodes == 300)
        #expect(cache.statistics.hits == 300 * renders)
        #expect(payloads.allSatisfy { cache.fingerprint(for: $0) != nil })
    }
}

// MARK: - Diagnostics

struct DiagnosticsTests {
    @Test func summaryContainsTheRequiredFieldsAndNoIdentifiers() throws {
        var diagnostics = MeasurementDiagnostics(
            input: .init(processingSampleRate: 48_000, sessionSampleRate: 44_100, format: "Float32 · 1 channel · non-interleaved",
                         route: "MicrophoneBuiltIn", isDemo: false),
            configuration: try SpectrumConfiguration(sampleRate: 48_000))
        diagnostics.processing.processedSamples = 480_000
        diagnostics.processing.stream = StreamReport(buffers: 100, duplicateBuffers: 1, sampleTimeTransitions: 99,
                                                     integrity: .sampleTime)
        diagnostics.processing.maxLatencyMilliseconds = 12.5
        diagnostics.recordedSeconds = 10
        diagnostics.rejection = .discontinuity
        let summary = diagnostics.summary
        // Numbers are formatted for the current locale, so expectations use the same formatters.
        let rate = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...2))
        for fragment in ["MicrophoneBuiltIn", "Float32", "N=2048", "480000", "duplicate 1", "sampleTime",
                         "discontinuity", "quality \(AnalysisVersions.current.quality)",
                         "\(48_000.0.formatted(rate)) Hz", "\(44_100.0.formatted(rate)) Hz",
                         12.5.formatted(.number.precision(.fractionLength(1)))] {
            #expect(summary.contains(fragment), "missing \(fragment)")
        }
        // No audio and no device or user identifiers.
        #expect(!summary.contains("uid"))
    }
}

// MARK: - Fixtures

enum Fixtures {
    static func result(sampleRate: Double = 48_000) throws -> CaptureResult {
        let processor = try SpectralAccumulator(sampleRate: sampleRate, duration: 1)
        let samples = (0..<processor.targetSamples).map { DemoSignal.motor.sample(at: $0, sampleRate: sampleRate) }
        samples.withUnsafeBufferPointer { processor.consume($0) }
        let snapshot = processor.snapshot()
        let analysis = try #require(snapshot.analysis)
        return CaptureResult(input: .init(id: "demo", name: "Demo", sampleRate: sampleRate, channels: 1, isDemo: true),
                             levels: snapshot.levels, duration: 1, analysis: analysis)
    }

    static func analysis(_ analysis: SpectralAnalysis, quality: MeasurementQuality) -> SpectralAnalysis {
        SpectralAnalysis(configuration: analysis.configuration, medianBandShares: analysis.medianBandShares,
                         bandMedianAbsoluteDeviations: analysis.bandMedianAbsoluteDeviations, medians: analysis.medians,
                         medianAbsoluteDeviations: analysis.medianAbsoluteDeviations, quality: quality)
    }

    static func fingerprint(analysis: SpectralAnalysis, versions: AnalysisVersions?,
                            decision: QualityDecision?) -> AcousticFingerprint {
        AcousticFingerprint(id: UUID(), timestamp: .now,
                            input: .init(id: "demo", name: "Demo", sampleRate: 48_000, channels: 1, isDemo: true),
                            machineName: "Fan", operatingSpeed: "1", duration: 1, version: SpectralAnalysis.version,
                            analysis: analysis, versions: versions, qualityDecision: decision)
    }

    static func currentFingerprint() throws -> AcousticFingerprint {
        let analysis = try #require(try result().analysis)
        return fingerprint(analysis: analysis, versions: .current, decision: .init(accepted: true, policy: .current))
    }
}

struct BandComparisonTests {
    @Test func comparesAgainstMedianAndRejectsMissingOrDuplicateReferences() throws {
        let references = try (0..<3).map { _ in try Fixtures.currentFingerprint() }
        let current = try Fixtures.currentFingerprint()
        let matching = try #require(BandComparison(measurement: current, references: references))
        #expect(matching.bands.count == 32)
        #expect(matching.largestDifferences.isEmpty)
        #expect(BandComparison(measurement: current, references: Array(references.prefix(2))) == nil)
        #expect(BandComparison(measurement: current, references: Array(repeating: references[0], count: 3)) == nil)
    }
}
