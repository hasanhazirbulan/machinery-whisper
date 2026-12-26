import Foundation
import SwiftData
import Testing
@testable import MyApp

@MainActor
struct MachineryWhisperTests {
    @Test func `Capture completes at ten seconds of samples`() async throws {
        let source = FakeAudioSource()
        source.framesPerPoll = 20
        let capture = MeasurementCapture(source: source, pollInterval: .zero)
        let result = try await capture.record { _ in true }
        #expect(result.duration == 10)
        #expect(result.levels.frames == 100)
        #expect(capture.elapsed == 10)
        #expect(source.pollCount == 5)
        #expect(source.stopCount == 1)
    }

    @Test func `Cancellation releases the audio source`() async throws {
        let source = FakeAudioSource()
        source.framesPerPoll = 0
        let capture = MeasurementCapture(source: source)
        let recording = Task { try await capture.record { _ in true } }
        await source.waitForStart()
        recording.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await recording.value
        }
        #expect(source.stopCount == 1)
        #expect(!capture.isRecording)
    }

    @Test func `Permission denial leaves the source unopened`() async {
        let source = FakeAudioSource()
        source.permission = false
        let capture = MeasurementCapture(source: source)
        await #expect(throws: CaptureError.permission) {
            _ = try await capture.record { _ in true }
        }
        #expect(source.startCount == 0)
        #expect(!capture.isRecording)
    }

    @Test(arguments: [Float(0), Float(1)])
    func `Invalid audio releases the source`(sample: Float) async {
        let source = FakeAudioSource()
        source.sample = sample
        let capture = MeasurementCapture(source: source, pollInterval: .zero)
        let error: CaptureError = sample == 0 ? .silence : .clipping
        await #expect(throws: error) {
            _ = try await capture.record { _ in true }
        }
        #expect(source.stopCount == 1)
    }

    @Test func `References stop at three and stay isolated by profile and source`() async throws {
        let configuration = ModelConfiguration(isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: FanProfile.self, configurations: configuration)
        let context = container.mainContext
        let profile = FanProfile(name: "Fan A", speed: "2", position: "20 cm")
        let other = FanProfile(name: "Fan B", speed: "1", position: "30 cm")
        context.insert(profile)
        context.insert(other)

        let source = FakeAudioSource()
        let capture = MeasurementCapture(source: source, pollInterval: .zero)
        for _ in 0..<4 {
            let result = try await capture.record(acceptsInput: profile.accepts)
            let count = profile.referenceCount(isDemo: result.input.isDemo)
            let measurement = LevelMeasurement(result: result, isReference: count < FanProfile.referenceGoal)
            context.insert(measurement)
            measurement.profile = profile
            try context.save()
        }

        #expect(profile.referenceCount(isDemo: true) == 3)
        #expect(profile.referenceCount(isDemo: false) == 0)
        #expect(profile.history.count == 4)
        #expect(other.referenceCount(isDemo: true) == 0)
        #expect(other.history.isEmpty)
        #expect(!profile.accepts(AudioInput(id: "other", name: "Diğer", sampleRate: 10, channels: 1, isDemo: true)))
    }

    @Test func `RMS weights buffers by sample count and peak uses magnitude`() {
        var analyzer = LevelAnalyzer()
        [Float(-0.5), 0.5].withUnsafeBufferPointer { analyzer.consume($0) }
        [Float(0)].withUnsafeBufferPointer { analyzer.consume($0) }
        #expect(abs(analyzer.summary.rms - sqrt(0.5 / 3)) < 1e-10)
        #expect(analyzer.summary.peak == 0.5)
        #expect(analyzer.summary.liveRMS == 0)
        #expect(analyzer.summary.frames == 3)
    }
}

@MainActor
private final class FakeAudioSource: MeasurementSource {
    var permission = true
    var framesPerPoll = 100
    var sample: Float = 0.25
    private(set) var startCount = 0
    private(set) var stopCount = 0
    private(set) var pollCount = 0
    private var targetFrames = 0
    private var analyzer = LevelAnalyzer()
    private var started: CheckedContinuation<Void, Never>?
    private let input = AudioInput(id: "test", name: "Test", sampleRate: 10, channels: 1, isDemo: true)

    func requestPermission() async -> Bool { permission }

    func waitForStart() async {
        if startCount == 0 {
            await withCheckedContinuation { started = $0 }
        }
    }

    func start(duration: Double) throws -> AudioInput {
        startCount += 1
        targetFrames = Int(duration * input.sampleRate)
        analyzer = LevelAnalyzer()
        started?.resume()
        started = nil
        return input
    }

    func snapshot() throws -> LevelSummary {
        pollCount += 1
        let count = min(framesPerPoll, targetFrames - analyzer.summary.frames)
        Array(repeating: sample, count: count).withUnsafeBufferPointer { analyzer.consume($0) }
        return analyzer.summary
    }

    func stop() { stopCount += 1 }
}
