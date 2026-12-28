import Darwin
import Foundation

// MARK: - Timestamps

/// How strongly the continuity of a PCM stream was established, ordered weakest → strongest.
/// A measurement records the weakest level used for any buffer transition.
enum TimestampIntegrity: String, Codable, Comparable, Sendable {
    /// At least one buffer transition could be verified by neither sample time nor host time.
    case unverified
    /// The weakest verified transition used host-clock frame accounting (fallback).
    case hostTime
    /// Every transition was verified with sample-accurate timestamps.
    case sampleTime
    /// Samples were generated or supplied in-process and are contiguous by construction.
    case generated

    private var rank: Int {
        switch self {
        case .unverified: 0
        case .hostTime: 1
        case .sampleTime: 2
        case .generated: 3
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rank < rhs.rank }
}

/// The usable parts of an `AVAudioTime`. Each field is validated independently; `nil` means unusable.
struct AudioTimestamp: Equatable, Sendable {
    var sampleTime: Int64?
    var hostTime: UInt64?
}

/// Converts mach host ticks to seconds. The timebase is read once, outside the real-time audio thread.
struct HostClock: Sendable {
    let secondsPerTick: Double

    init() {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        secondsPerTick = timebase.denom == 0 ? 1e-9 : Double(timebase.numer) / Double(timebase.denom) * 1e-9
    }

    init(secondsPerTick: Double) {
        self.secondsPerTick = secondsPerTick
    }

    static func now() -> UInt64 { mach_absolute_time() }

    func seconds(from start: UInt64, to end: UInt64) -> Double {
        end >= start ? Double(end - start) * secondsPerTick : -Double(start - end) * secondsPerTick
    }
}

/// Decides whether each incoming buffer continues the previous one.
///
/// Policy, per buffer transition:
/// 1. Both buffers have a valid sample time → the new sample time must equal previous start + previous length.
///    Larger is a gap (dropped samples), smaller is an overlap. An identical start and length is a duplicate.
///    Differences up to `sampleTolerance` are rounding between hardware and tap timelines, not lost audio.
/// 2. Otherwise, if a host-time anchor exists and this buffer has a valid host time → cumulative frame accounting:
///    `hostElapsed − framesSinceAnchor / sampleRate` must stay within `toleranceFraction × bufferDuration`
///    (at least `minimumToleranceSeconds`). This detects any loss of at least about half a buffer, but not smaller gaps.
/// 3. Otherwise the transition is unverified. The weakest level is reported. The quality policy decides whether
///    unverified streams are acceptable, so a discontinuity is never accepted silently.
struct StreamContinuityTracker: Sendable {
    enum Decision: Equatable, Sendable {
        /// Continue. `nil` for the first buffer, which has no preceding transition.
        case accept(TimestampIntegrity?)
        case duplicate
        case gap(samples: Int)
        case overlap
    }

    let sampleRate: Double
    let clock: HostClock
    var sampleTolerance: Int64 = 2
    var toleranceFraction = 0.5
    var minimumToleranceSeconds = 0.001

    private var previousStart: AudioTimestamp?
    private var previousCount = 0
    private var expectedSampleTime: Int64?
    private var hostAnchor: UInt64?
    private var framesSinceHostAnchor = 0

    init(sampleRate: Double, clock: HostClock = HostClock()) {
        self.sampleRate = sampleRate
        self.clock = clock
    }

    mutating func evaluate(_ timestamp: AudioTimestamp, count: Int) -> Decision {
        guard let previous = previousStart else {
            commit(timestamp, count: count, verifiedBy: nil)
            return .accept(nil)
        }
        if count == previousCount, isSameStart(timestamp, previous) { return .duplicate }
        if let sampleTime = timestamp.sampleTime, let expected = expectedSampleTime {
            let delta = sampleTime - expected
            if delta > sampleTolerance { return .gap(samples: Int(clamping: delta)) }
            if delta < -sampleTolerance { return .overlap }
            commit(timestamp, count: count, verifiedBy: .sampleTime)
            return .accept(.sampleTime)
        }
        if let hostTime = timestamp.hostTime, let anchor = hostAnchor {
            let drift = clock.seconds(from: anchor, to: hostTime) - Double(framesSinceHostAnchor) / sampleRate
            let tolerance = max(minimumToleranceSeconds, toleranceFraction * Double(max(count, previousCount)) / sampleRate)
            if drift > tolerance { return .gap(samples: Int((drift * sampleRate).rounded())) }
            if drift < -tolerance { return .overlap }
            commit(timestamp, count: count, verifiedBy: .hostTime)
            return .accept(.hostTime)
        }
        commit(timestamp, count: count, verifiedBy: .unverified)
        return .accept(.unverified)
    }

    private func isSameStart(_ lhs: AudioTimestamp, _ rhs: AudioTimestamp) -> Bool {
        if let left = lhs.sampleTime, let right = rhs.sampleTime { return left == right }
        if lhs.sampleTime == nil, rhs.sampleTime == nil, let left = lhs.hostTime, let right = rhs.hostTime {
            return left == right
        }
        return false
    }

    private mutating func commit(_ timestamp: AudioTimestamp, count: Int, verifiedBy level: TimestampIntegrity?) {
        if let sampleTime = timestamp.sampleTime {
            expectedSampleTime = sampleTime + Int64(count)
        } else if level == .hostTime, let expected = expectedSampleTime {
            // Host accounting proved continuity, so the sample-time expectation can be carried forward.
            expectedSampleTime = expected + Int64(count)
        } else {
            expectedSampleTime = nil
        }
        if hostAnchor == nil, let hostTime = timestamp.hostTime {
            hostAnchor = hostTime
            framesSinceHostAnchor = count
        } else if hostAnchor != nil {
            framesSinceHostAnchor += count
        }
        previousStart = timestamp
        previousCount = count
    }
}

/// Stream-level integrity counters published by the PCM ring (or synthesized for in-process sources).
struct StreamReport: Equatable, Sendable {
    var buffers = 0
    var droppedSamples = 0
    var missingBuffers = 0
    var duplicateBuffers = 0
    var discontinuities = 0
    var formatChanged = false
    var sampleTimeTransitions = 0
    var hostTimeTransitions = 0
    var unverifiedTransitions = 0
    var buffersWithoutSampleTime = 0
    var buffersWithoutHostTime = 0
    var integrity: TimestampIntegrity = .generated

    /// In-process samples: contiguous by construction, no timestamps involved.
    static let generated = StreamReport()

    /// A live stream starts with the strongest real-world level and is downgraded per transition.
    static let live = StreamReport(integrity: .sampleTime)
}

// MARK: - Processing format

/// The PCM format the FFT actually processes. The tap's format is authoritative: samples are never relabelled.
struct ProcessingFormat: Equatable, Sendable {
    static let supportedSampleRates: Set<Double> = [44_100, 48_000]

    let sampleRate: Double
    let channelCount: Int
    let sessionSampleRate: Double

    /// The audio session may report a different nominal rate than the delivered PCM. That is legitimate;
    /// the delivered rate is used for analysis and the difference is shown in diagnostics.
    var sessionRateDiffers: Bool { abs(sessionSampleRate - sampleRate) > 0.5 }

    static func resolve(formatSampleRate: Double, sessionSampleRate: Double, channelCount: Int,
                        isFloat32: Bool, isInterleaved: Bool) throws -> ProcessingFormat {
        // Channel 0 is analysed. Interleaved data is only safe to read as channel 0 when mono.
        guard isFloat32, channelCount > 0, !isInterleaved || channelCount == 1 else { throw CaptureError.inputFormat }
        guard formatSampleRate.isFinite, supportedSampleRates.contains(formatSampleRate) else {
            throw CaptureError.sampleRate
        }
        return ProcessingFormat(sampleRate: formatSampleRate, channelCount: channelCount,
                                sessionSampleRate: sessionSampleRate)
    }
}

// MARK: - Diagnostics

/// Per-measurement processing counters. Contains no PCM.
struct ProcessingDiagnostics: Equatable, Sendable {
    var stream = StreamReport()
    var processedSamples = 0
    var validFrames = 0
    var silentFrames = 0
    var invalidFrames = 0
    /// Age of the oldest unread sample when the DSP queue picked it up (tap → DSP).
    var meanLatencyMilliseconds: Double?
    var maxLatencyMilliseconds: Double?
    /// Longest single DSP tick (copy + FFT + feature extraction).
    var maxTickMilliseconds: Double?
}

/// Static description of the capture input. Holds no personal information: only formats and the port type.
struct InputDiagnostics: Equatable, Sendable {
    var processingSampleRate: Double
    var sessionSampleRate: Double?
    var format: String
    var route: String
    var isDemo: Bool
}

struct MeasurementDiagnostics: Equatable, Sendable {
    var input: InputDiagnostics?
    var configuration: SpectrumConfiguration?
    var processing = ProcessingDiagnostics()
    var recordedSeconds = 0.0
    var rejection: CaptureError?
    var cancelled = false
    /// Capture finished and passed the live quality checks.
    var completed = false
    var versions = AnalysisVersions.current

    var outcome: String {
        if cancelled { return "cancelled" }
        if let rejection { return "rejected (\(rejection.rawValue))" }
        return completed ? "accepted" : "in progress"
    }

    /// Plain-text summary for copying. Developer-facing; contains no audio and no personal data.
    var summary: String {
        let number = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...2))
        var lines = ["Machinery Whisper · measurement diagnostics"]
        if let input {
            lines.append("Source: \(input.isDemo ? "simulator demo" : "device") · route: \(input.route)")
            lines.append("Processing sample rate: \(input.processingSampleRate.formatted(number)) Hz")
            lines.append("Session sample rate: \(input.sessionSampleRate.map { "\($0.formatted(number)) Hz" } ?? "none")")
            lines.append("Input format: \(input.format)")
        }
        if let configuration {
            lines.append("FFT: N=\(configuration.fftSize), hop=\(configuration.hopSize), \(configuration.window), "
                         + "\(configuration.bandCount) bands, \(configuration.lowerHz.formatted(number))–"
                         + "\(configuration.upperHz.formatted(number)) Hz")
        }
        let stream = processing.stream
        lines.append("Processed samples: \(processing.processedSamples) · duration: \(recordedSeconds.formatted(number)) s")
        lines.append("Windows: valid \(processing.validFrames), silent \(processing.silentFrames), invalid \(processing.invalidFrames)")
        lines.append("Buffers: \(stream.buffers), missing \(stream.missingBuffers), duplicate \(stream.duplicateBuffers), "
                     + "discontinuities \(stream.discontinuities), dropped samples \(stream.droppedSamples)")
        lines.append("Timestamps: \(stream.integrity.rawValue) · sampleTime \(stream.sampleTimeTransitions), "
                     + "hostTime \(stream.hostTimeTransitions), unverified \(stream.unverifiedTransitions)")
        lines.append("Invalid sampleTime: \(stream.buffersWithoutSampleTime), invalid hostTime: \(stream.buffersWithoutHostTime)")
        lines.append("Format changed: \(stream.formatChanged ? "yes" : "no")")
        lines.append("Latency avg/max: \(Self.milliseconds(processing.meanLatencyMilliseconds)) / "
                     + "\(Self.milliseconds(processing.maxLatencyMilliseconds)) · DSP tick max: "
                     + Self.milliseconds(processing.maxTickMilliseconds))
        lines.append("Result: \(outcome)")
        lines.append("Versions: schema \(versions.schema), features \(versions.features), FFT \(versions.fft), quality \(versions.quality)")
        return lines.joined(separator: "\n")
    }

    private static func milliseconds(_ value: Double?) -> String {
        value.map { "\($0.formatted(.number.precision(.fractionLength(1)))) ms" } ?? "none"
    }
}
