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
    case microphoneBusy

    /// Audio-system hiccups that a fresh attempt usually clears. Problems with the sound itself, the profile,
    /// permission or a real interruption are reported to the user instead.
    var isTransient: Bool {
        switch self {
        case .microphone, .microphoneBusy, .inputChanged, .sampleRate, .inputFormat, .missingBuffers,
             .formatChanged, .discontinuity, .timestampUnavailable: true
        case .permission, .interrupted, .profileInput, .silence, .clipping, .incomplete, .invalidSamples,
             .insufficientFrames: false
        }
    }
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
    // Created per attempt, after the session is configured. A fresh engine never carries over a stale
    // hardware format from an earlier route, and discarded `@State` instances never allocate one.
    private var engine: AVAudioEngine?
    private let session = AVAudioSession.sharedInstance()
    private var service: AudioProcessingService?
    private var input: AudioInput?
    private var microphoneUID: String?
    private var hasTap = false
    private var active = false
    private var observers: [NSObjectProtocol] = []
    private var events = OSAllocatedUnfairLock<CaptureError?>(initialState: nil)
    private(set) var inputDiagnostics: InputDiagnostics?

    /// Hardware model, e.g. "iPhone17,1". Every iPhone reports the same built-in microphone UID, so the model
    /// keeps references restored to a different phone from being compared with its microphone. Stays on device.
    private static let model: String = {
        var info = utsname()
        uname(&info)
        return withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }()

    func requestPermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    /// Fails with `microphoneBusy` when iOS refuses the microphone, e.g. during a call.
    private func activateSession() throws {
        do {
            try session.setCategory(.record, mode: .measurement)
            // A preference only: keeps one rate per profile when another app left the hardware at 44.1 kHz.
            try? session.setPreferredSampleRate(48_000)
            try session.setActive(true)
            active = true
        } catch {
            throw CaptureError.microphoneBusy
        }
    }

    func start(duration: Double) throws -> AudioInput {
        do {
            try activateSession()
            guard session.isInputAvailable,
                  let microphone = session.availableInputs?.first(where: { $0.portType == .builtInMic }) else {
                throw CaptureError.microphone
            }
            try? session.setPreferredInput(microphone)
            // The route can take a moment to follow the preference; `MeasurementCapture` retries this failure.
            guard let port = session.currentRoute.inputs.first, port.portType == .builtInMic,
                  port.uid == microphone.uid else {
                throw CaptureError.microphone
            }
            microphoneUID = port.uid
            let engine = AVAudioEngine()
            self.engine = engine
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
            // Installing a tap whose rate differs from the hardware raises an exception, so settle first.
            guard node.inputFormat(forBus: 0).sampleRate == format.sampleRate else { throw CaptureError.formatChanged }
            // The tap's rate is authoritative. One channel is analysed, whatever count the hardware reports.
            let input = AudioInput(id: "\(port.uid)|\(Self.model)", name: port.portName,
                                   sampleRate: resolved.sampleRate, channels: 1, isDemo: false)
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
            observeSession(engine: engine, microphoneUID: port.uid)
            do { try engine.start() } catch { throw CaptureError.microphoneBusy }
            return input
        } catch {
            stop()
            throw error
        }
    }

    func snapshot() throws -> LevelSummary { try processingSnapshot().levels }

    func processingSnapshot() throws -> ProcessingSnapshot {
        if let error = events.withLock({ $0 }) { throw error }
        guard input != nil, let service else { throw CaptureError.interrupted }
        guard session.currentRoute.inputs.first?.uid == microphoneUID else { throw CaptureError.inputChanged }
        // The engine stops itself when its configuration changes; a new attempt starts with a fresh one.
        guard engine?.isRunning == true else { throw CaptureError.formatChanged }
        return service.snapshot()
    }

    func stop() {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
        engine?.stop()
        if hasTap {
            engine?.inputNode.removeTap(onBus: 0)
            hasTap = false
        }
        engine = nil
        service?.stop()
        service = nil
        input = nil
        microphoneUID = nil
        if active {
            try? session.setPreferredInput(nil)
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            active = false
        }
    }

    /// Reports only changes that affect this measurement. iOS also posts these notifications for harmless
    /// reasons, such as our own session setup or the end of an earlier interruption.
    private func observeSession(engine: AVAudioEngine, microphoneUID: String) {
        let events = OSAllocatedUnfairLock<CaptureError?>(initialState: nil)
        self.events = events
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: session, queue: nil) { note in
                guard note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                        == AVAudioSession.InterruptionType.began.rawValue else { return }
                events.withLock { $0 = $0 ?? .interrupted }
            },
            // Format changes are caught per buffer by the tap, so only a different microphone matters here.
            center.addObserver(forName: AVAudioSession.routeChangeNotification, object: session, queue: nil) { _ in
                guard AVAudioSession.sharedInstance().currentRoute.inputs.first?.uid != microphoneUID else { return }
                events.withLock { $0 = $0 ?? .inputChanged }
            },
            // The engine has stopped itself and its I/O format may have changed (sample rate, channels).
            center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { _ in
                events.withLock { $0 = $0 ?? .formatChanged }
            },
            center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: session, queue: nil) { _ in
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
    /// Automatic restarts of the current measurement after transient audio problems.
    private(set) var restarts = 0
    private(set) var spectrum: SpectrumSnapshot?
    private(set) var spectrumConfiguration: SpectrumConfiguration?
    /// Developer diagnostics of the latest attempt, including failed ones.
    private(set) var diagnostics: MeasurementDiagnostics?

    private let source: any MeasurementSource
    private let pollInterval: Duration
    private let watchdog: WatchdogClock
    private let maximumRestarts: Int
    private let restartDelay: Duration

    /// The watchdog fails an attempt that has not completed `duration + 2 s` after it started (stalled audio),
    /// or that has received no audio at all after 3 s.
    init(source: any MeasurementSource, duration: Double = standardDuration,
         pollInterval: Duration = .milliseconds(60), watchdog: WatchdogClock = .continuous,
         maximumRestarts: Int = 2, restartDelay: Duration = .milliseconds(400)) {
        self.source = source
        self.duration = duration
        self.pollInterval = pollInterval
        self.watchdog = watchdog
        self.maximumRestarts = maximumRestarts
        self.restartDelay = restartDelay
    }

    /// Records a rejection decided after capture (e.g. when the measurement is turned into a fingerprint).
    func noteRejection(_ error: CaptureError) {
        diagnostics?.rejection = error
    }

    /// Records one complete measurement. A transient audio problem discards the attempt and starts over, so
    /// a measurement is always one continuous recording and never stitched together.
    func record(acceptsInput: (AudioInput) -> Bool) async throws -> CaptureResult {
        restarts = 0
        resetAttempt()
        diagnostics = nil
        guard await source.requestPermission() else { throw CaptureError.permission }
        defer { isRecording = false }
        while true {
            do {
                try Task.checkCancellation()
                return try await attempt(acceptsInput: acceptsInput)
            } catch let error as CaptureError where error.isTransient && restarts < maximumRestarts {
                restarts += 1
                resetAttempt()
                do {
                    try await Task.sleep(for: restartDelay)
                } catch {
                    diagnostics?.cancelled = true
                    throw error
                }
            }
        }
    }

    private func resetAttempt() {
        elapsed = 0
        liveDBFS = -120
        spectrum = nil
    }

    private func attempt(acceptsInput: (AudioInput) -> Bool) async throws -> CaptureResult {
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
        defer { source.stop() }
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
        let started = watchdog.now()
        let deadline = started + .seconds(duration + 2)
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
            let now = watchdog.now()
            guard now < deadline, levels.frames > 0 || now < started + .seconds(3) else { throw CaptureError.missingBuffers }
            try await Task.sleep(for: pollInterval)
        }
    }
}
