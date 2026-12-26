import AVFoundation
import Foundation
import Observation
import os

struct AudioInput: Codable, Equatable, Sendable {
    let id: String
    let name: String
    /// Rate of the PCM actually delivered to the analysis (the tap format), not the session's nominal rate.
    let sampleRate: Double
    let channels: Int
    let isDemo: Bool
}

struct LevelSummary: Sendable {
    var rms: Double = 0
    var peak: Double = 0
    var liveRMS: Double = 0
    var frames: Int = 0

    static func decibels(_ amplitude: Double) -> Double {
        20 * log10(max(amplitude, 0.000_001))
    }
}

protocol AudioAnalyzing: Sendable {
    mutating func consume(_ samples: UnsafeBufferPointer<Float>)
    var summary: LevelSummary { get }
}

struct LevelAnalyzer: AudioAnalyzing {
    private var sumOfSquares = 0.0
    private(set) var summary = LevelSummary()

    mutating func consume(_ samples: UnsafeBufferPointer<Float>) {
        guard !samples.isEmpty else { return }
        var energy = 0.0
        for sample in samples {
            let value = Double(sample)
            let magnitude = value.isFinite ? abs(value) : 1
            energy += magnitude * magnitude
            summary.peak = max(summary.peak, magnitude)
        }
        sumOfSquares += energy
        summary.frames += samples.count
        summary.rms = sqrt(sumOfSquares / Double(summary.frames))
        summary.liveRMS = sqrt(energy / Double(samples.count))
    }
}

/// Raw values are stable identifiers: they are stored in quality decisions and diagnostics.
enum CaptureError: String, Error, Codable, Equatable, Sendable {
    case permission, microphone, interrupted, inputChanged, profileInput, silence, clipping, incomplete
    case sampleRate, missingBuffers, invalidSamples, insufficientFrames
    // Phase 2.1 stream-integrity failures.
    case formatChanged, discontinuity, timestampUnavailable, inputFormat
}

struct CaptureResult {
    let input: AudioInput
    let levels: LevelSummary
    let duration: Double
    var analysis: SpectralAnalysis? = nil
}

@MainActor
protocol MeasurementSource {
    func requestPermission() async -> Bool
    func start(duration: Double) throws -> AudioInput
    func snapshot() throws -> LevelSummary
    func processingSnapshot() throws -> ProcessingSnapshot
    func stop()
    /// Format and route facts for developer diagnostics. Never contains audio or personal data.
    var inputDiagnostics: InputDiagnostics? { get }
}

extension MeasurementSource {
    func processingSnapshot() throws -> ProcessingSnapshot {
        ProcessingSnapshot(levels: try snapshot())
    }

    var inputDiagnostics: InputDiagnostics? { nil }
}

@MainActor
enum AudioSource {
    nonisolated static var isDemo: Bool {
        #if targetEnvironment(simulator)
        true
        #else
        false
        #endif
    }

    /// Visual-check hook: `MW_DEMO_SIGNAL=motorVariant` in the launch environment makes the simulator demo
    /// produce a different (still labelled demo) signal, so the reference comparison shows real differences.
    /// Compiled only into DEBUG simulator builds; Release and device builds always use the default source.
    private static var demoSignalOverride: DemoSignal? {
        #if DEBUG && targetEnvironment(simulator)
        ProcessInfo.processInfo.environment["MW_DEMO_SIGNAL"] == "motorVariant" ? .motorVariant : nil
        #else
        nil
        #endif
    }

    static func make() -> any MeasurementSource {
        #if targetEnvironment(simulator)
        DemoAudioSource(signal: demoSignalOverride ?? .motor)
        #else
        MicrophoneSource()
        #endif
    }
}

@MainActor
final class DemoAudioSource: MeasurementSource {
    private let signal: DemoSignal
    private let pacing: DemoPacing
    private var service: AudioProcessingService?
    private let input = AudioInput(id: "demo", name: String(localized: "Simulator demo"),
                                   sampleRate: 48_000, channels: 1, isDemo: true)

    init(signal: DemoSignal = .motor, pacing: DemoPacing = .realTime) {
        self.signal = signal
        self.pacing = pacing
    }

    var inputDiagnostics: InputDiagnostics? {
        InputDiagnostics(processingSampleRate: input.sampleRate, sessionSampleRate: nil,
                         format: "Float32 · 1 channel · synthetic", route: "simulator demo", isDemo: true)
    }

    func requestPermission() async -> Bool { true }

    func start(duration: Double) throws -> AudioInput {
        service = try AudioProcessingService(sampleRate: input.sampleRate, duration: duration, demo: signal, pacing: pacing)
        return input
    }

    func snapshot() throws -> LevelSummary { try processingSnapshot().levels }

    func processingSnapshot() throws -> ProcessingSnapshot {
        guard let service else { throw CaptureError.incomplete }
        return service.snapshot()
    }

    func stop() {
        service?.stop()
        service = nil
    }
}

extension AudioTimestamp {
    /// Validates sample time and host time independently. A sample time on a different timeline than the
    /// delivered PCM (rate mismatch) cannot be compared with frame counts and is treated as unusable.
    init(_ time: AVAudioTime, formatSampleRate: Double) {
        sampleTime = time.isSampleTimeValid && time.sampleRate == formatSampleRate ? time.sampleTime : nil
        hostTime = time.isHostTimeValid && time.hostTime != 0 ? time.hostTime : nil
    }
}

#if os(iOS)
@MainActor
final class MicrophoneSource: MeasurementSource {
    // SwiftUI re-evaluates `@State` initial values on every parent render, so the engine is only
    // allocated once a measurement actually starts instead of for every discarded source instance.
    private lazy var engine = AVAudioEngine()
    private let session = AVAudioSession.sharedInstance()
    private var service: AudioProcessingService?
    private var input: AudioInput?
    private var hasTap = false
    private var active = false
    private var observers: [NSObjectProtocol] = []
    private var events = OSAllocatedUnfairLock<CaptureError?>(initialState: nil)
    private(set) var inputDiagnostics: InputDiagnostics?

    func requestPermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    func start(duration: Double) throws -> AudioInput {
        do {
            try session.setCategory(.record, mode: .measurement)
            try session.setActive(true)
            active = true
            guard let microphone = session.availableInputs?.first(where: { $0.portType == .builtInMic }) else {
                throw CaptureError.microphone
            }
            try session.setPreferredInput(microphone)
            guard let port = session.currentRoute.inputs.first, port.portType == .builtInMic,
                  port.uid == microphone.uid else {
                throw CaptureError.microphone
            }
            // The engine is created here, after the session is configured, so its input format is current.
            let node = engine.inputNode
            let format = node.outputFormat(forBus: 0)
            inputDiagnostics = InputDiagnostics(
                processingSampleRate: format.sampleRate, sessionSampleRate: session.sampleRate,
                format: "\(format.commonFormat == .pcmFormatFloat32 ? "Float32" : "not Float32") · "
                    + "\(format.channelCount) ch · \(format.isInterleaved ? "interleaved" : "non-interleaved")",
                route: port.portType.rawValue, isDemo: false)
            let resolved = try ProcessingFormat.resolve(
                formatSampleRate: format.sampleRate, sessionSampleRate: session.sampleRate,
                channelCount: Int(format.channelCount), isFloat32: format.commonFormat == .pcmFormatFloat32,
                isInterleaved: format.isInterleaved)
            // The tap's rate is authoritative. Channel identity is kept from Phase 1 for profile compatibility.
            let input = AudioInput(id: port.uid, name: port.portName, sampleRate: resolved.sampleRate,
                                   channels: session.inputNumberOfChannels, isDemo: false)
            self.input = input
            let service = try AudioProcessingService(sampleRate: resolved.sampleRate, duration: duration)
            self.service = service
            let ring = service.buffer
            let expectedRate = format.sampleRate
            let expectedChannels = format.channelCount
            node.installTap(onBus: 0, bufferSize: 1024, format: format) { @Sendable buffer, time in
                // Real-time thread: only comparisons, one timestamp read and a bounded copy.
                let arrival = HostClock.now()
                guard buffer.format.sampleRate == expectedRate, buffer.format.channelCount == expectedChannels else {
                    ring.markFormatChanged()
                    return
                }
                let count = Int(buffer.frameLength)
                guard count > 0, let mono = buffer.floatChannelData?[0] else {
                    ring.markMissing(count: count)
                    return
                }
                ring.write(mono, count: count, timestamp: AudioTimestamp(time, formatSampleRate: expectedRate),
                           arrival: arrival)
            }
            hasTap = true
            observeSession()
            try engine.start()
            return input
        } catch {
            stop()
            throw error
        }
    }

    func snapshot() throws -> LevelSummary { try processingSnapshot().levels }

    func processingSnapshot() throws -> ProcessingSnapshot {
        if let error = events.withLock({ $0 }) { throw error }
        guard let input, session.currentRoute.inputs.first?.uid == input.id else { throw CaptureError.inputChanged }
        guard engine.isRunning, let service else { throw CaptureError.interrupted }
        return service.snapshot()
    }

    func stop() {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
        engine.stop()
        if hasTap {
            engine.inputNode.removeTap(onBus: 0)
            hasTap = false
        }
        engine.reset()
        service?.stop()
        service = nil
        input = nil
        if active {
            try? session.setPreferredInput(nil)
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            active = false
        }
    }

    private func observeSession() {
        let events = OSAllocatedUnfairLock<CaptureError?>(initialState: nil)
        self.events = events
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: nil) { _ in
                events.withLock { $0 = $0 ?? .interrupted }
            },
            center.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: nil) { note in
                let reason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
                switch reason.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:)) {
                case .newDeviceAvailable, .oldDeviceUnavailable, .override, .noSuitableRouteForCategory:
                    events.withLock { $0 = $0 ?? .inputChanged }
                case .routeConfigurationChange:
                    events.withLock { $0 = $0 ?? .formatChanged }
                default:
                    break
                }
            },
            // The engine stops itself and its I/O format may have changed (sample rate, channels).
            center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { _ in
                events.withLock { $0 = $0 ?? .formatChanged }
            }
        ]
    }
}
#endif

/// Monotonic time source for the capture watchdog. Injectable so tests never fail on scheduler delays.
struct WatchdogClock: Sendable {
    let now: @Sendable () -> Duration

    static var continuous: WatchdogClock {
        let start = ContinuousClock.now
        return WatchdogClock { start.duration(to: .now) }
    }

    /// Time never advances: the watchdog cannot fire.
    static let frozen = WatchdogClock { .zero }
}

@MainActor
@Observable
final class MeasurementCapture {
    nonisolated static let standardDuration = 10.0

    let duration: Double
    private(set) var elapsed = 0.0
    private(set) var liveDBFS = -120.0
    private(set) var isRecording = false
    private(set) var spectrum: SpectrumSnapshot?
    private(set) var spectrumConfiguration: SpectrumConfiguration?
    /// Developer diagnostics of the latest attempt, including failed ones.
    private(set) var diagnostics: MeasurementDiagnostics?

    private let source: any MeasurementSource
    private let pollInterval: Duration
    private let watchdog: WatchdogClock

    /// The watchdog fails a capture that has not completed `duration + 2 s` after it started (stalled audio).
    init(source: any MeasurementSource, duration: Double = standardDuration,
         pollInterval: Duration = .milliseconds(60), watchdog: WatchdogClock = .continuous) {
        self.source = source
        self.duration = duration
        self.pollInterval = pollInterval
        self.watchdog = watchdog
    }

    /// Records a rejection decided after capture (e.g. when the measurement is turned into a fingerprint).
    func noteRejection(_ error: CaptureError) {
        diagnostics?.rejection = error
    }

    func record(acceptsInput: (AudioInput) -> Bool) async throws -> CaptureResult {
        elapsed = 0
        liveDBFS = -120
        spectrum = nil
        diagnostics = nil
        guard await source.requestPermission() else { throw CaptureError.permission }
        try Task.checkCancellation()
        let input: AudioInput
        do {
            input = try source.start(duration: duration)
        } catch {
            diagnostics = MeasurementDiagnostics(input: source.inputDiagnostics, rejection: error as? CaptureError)
            throw error
        }
        spectrumConfiguration = try? SpectrumConfiguration(sampleRate: input.sampleRate)
        diagnostics = MeasurementDiagnostics(input: source.inputDiagnostics, configuration: spectrumConfiguration)
        isRecording = true
        defer {
            source.stop()
            isRecording = false
        }
        do {
            let result = try await poll(input: input, acceptsInput: acceptsInput)
            diagnostics?.completed = true
            return result
        } catch is CancellationError {
            diagnostics?.cancelled = true
            throw CancellationError()
        } catch {
            diagnostics?.rejection = error as? CaptureError
            throw error
        }
    }

    private func poll(input: AudioInput, acceptsInput: (AudioInput) -> Bool) async throws -> CaptureResult {
        guard acceptsInput(input) else { throw CaptureError.profileInput }
        let deadline = watchdog.now() + .seconds(duration + 2)
        while true {
            try Task.checkCancellation()
            let snapshot = try source.processingSnapshot()
            let levels = snapshot.levels
            diagnostics?.processing = snapshot.diagnostics
            diagnostics?.recordedSeconds = Double(levels.frames) / input.sampleRate
            if let failure = snapshot.failure { throw failure }
            elapsed = min(duration, Double(levels.frames) / input.sampleRate)
            liveDBFS = LevelSummary.decibels(levels.liveRMS)
            spectrum = snapshot.spectrum
            if let analysis = snapshot.analysis {
                return CaptureResult(input: input, levels: levels,
                                     duration: Double(levels.frames) / input.sampleRate, analysis: analysis)
            }
            if !snapshot.expectsSpectrum {
                if levels.peak >= 0.999 { throw CaptureError.clipping }
                if elapsed >= duration {
                    guard LevelSummary.decibels(levels.rms) >= -60 else { throw CaptureError.silence }
                    return CaptureResult(input: input, levels: levels, duration: elapsed)
                }
            }
            guard watchdog.now() < deadline else { throw CaptureError.missingBuffers }
            try await Task.sleep(for: pollInterval)
        }
    }
}
