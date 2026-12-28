import Accelerate
import Foundation
import os

/// Preallocated, single-producer/single-consumer PCM ring. The lock covers only cursors, copies and
/// constant-time continuity arithmetic, so the audio callback never allocates or blocks for long.
/// Once the stream's integrity is broken (gap, overlap, format change) further audio is refused: the
/// measurement is already invalid and the DSP queue reports the failure on its next tick.
final class PCMBuffer: Sendable {
    struct ReadResult: Sendable {
        let count: Int
        let report: StreamReport
        /// Age of the oldest pending sample when it was read, in seconds.
        let latencySeconds: Double?

        var dropped: Int { report.droppedSamples }
    }

    private struct State {
        var samples: [Float]
        var read = 0
        var write = 0
        var available = 0
        var received = 0
        var tracker: StreamContinuityTracker
        var report = StreamReport.live
        var pendingSince: UInt64?
    }

    private let state: OSAllocatedUnfairLock<State>
    private let target: Int
    private let clock: HostClock

    init(capacity: Int, target: Int, sampleRate: Double = 48_000, clock: HostClock = HostClock()) {
        let tracker = StreamContinuityTracker(sampleRate: sampleRate, clock: clock)
        state = OSAllocatedUnfairLock(initialState: State(samples: .init(repeating: 0, count: capacity), tracker: tracker))
        self.target = target
        self.clock = clock
    }

    /// Called from the real-time audio thread.
    func write(_ source: UnsafePointer<Float>, count: Int, timestamp: AudioTimestamp, arrival: UInt64) {
        // The pointer is only used synchronously inside the critical section, so the unchecked variant is sound.
        state.withLockUnchecked { buffer in
            guard buffer.received < target, count > 0, !buffer.report.formatChanged,
                  buffer.report.discontinuities == 0 else { return }
            buffer.report.buffers += 1
            if timestamp.sampleTime == nil { buffer.report.buffersWithoutSampleTime += 1 }
            if timestamp.hostTime == nil { buffer.report.buffersWithoutHostTime += 1 }
            switch buffer.tracker.evaluate(timestamp, count: count) {
            case .duplicate:
                // The repeated audio is discarded; the policy decides whether any duplicate invalidates the measurement.
                buffer.report.duplicateBuffers += 1
                return
            case .gap(let samples):
                buffer.report.discontinuities += 1
                buffer.report.droppedSamples += samples
                return
            case .overlap:
                buffer.report.discontinuities += 1
                return
            case .accept(let level):
                switch level {
                case .sampleTime?: buffer.report.sampleTimeTransitions += 1
                case .hostTime?: buffer.report.hostTimeTransitions += 1
                case .unverified?: buffer.report.unverifiedTransitions += 1
                case .generated?, nil: break
                }
                if let level { buffer.report.integrity = min(buffer.report.integrity, level) }
            }
            let requested = min(count, target - buffer.received)
            let capacity = buffer.samples.count
            let copied = min(requested, capacity - buffer.available)
            let first = min(copied, capacity - buffer.write)
            let offset = buffer.write
            buffer.samples.withUnsafeMutableBufferPointer { destination in
                guard let base = destination.baseAddress else { return }
                base.advanced(by: offset).update(from: source, count: first)
                base.update(from: source.advanced(by: first), count: copied - first)
            }
            if buffer.available == 0, copied > 0 { buffer.pendingSince = arrival }
            buffer.received += requested
            buffer.report.droppedSamples += requested - copied
            buffer.write = (offset + copied) % capacity
            buffer.available += copied
        }
    }

    /// Phase 2 call shape: sample time only.
    func write(_ source: UnsafePointer<Float>, count: Int, sampleTime: Int64?) {
        write(source, count: count, timestamp: AudioTimestamp(sampleTime: sampleTime, hostTime: nil),
              arrival: HostClock.now())
    }

    /// A callback delivered no usable PCM (empty buffer or missing channel data).
    func markMissing(count: Int) {
        state.withLock { buffer in
            guard buffer.received < target else { return }
            buffer.report.missingBuffers += 1
            buffer.report.droppedSamples += max(1, count)
        }
    }

    /// A callback delivered PCM in a different format than the measurement was configured for.
    func markFormatChanged() {
        state.withLock { $0.report.formatChanged = true }
    }

    func read(into destination: inout [Float], now: UInt64 = HostClock.now()) -> ReadResult {
        // `destination` is only mutated synchronously inside the critical section.
        state.withLockUnchecked { buffer in
            let capacity = buffer.samples.count
            let count = min(destination.count, buffer.available)
            let first = min(count, capacity - buffer.read)
            destination.withUnsafeMutableBufferPointer { output in
                buffer.samples.withUnsafeBufferPointer { input in
                    guard let output = output.baseAddress, let input = input.baseAddress else { return }
                    output.update(from: input.advanced(by: buffer.read), count: first)
                    output.advanced(by: first).update(from: input, count: count - first)
                }
            }
            buffer.read = (buffer.read + count) % capacity
            buffer.available -= count
            var latency: Double?
            if count > 0, let since = buffer.pendingSince {
                latency = max(0, clock.seconds(from: since, to: now))
                // Remaining samples arrived no earlier than `since`; keeping it over-estimates, never hides, latency.
                if buffer.available == 0 { buffer.pendingSince = nil }
            }
            return ReadResult(count: count, report: buffer.report, latencySeconds: latency)
        }
    }
}

enum DemoSignal: Sendable {
    case sine(Double), motor, noise(seed: UInt64), silence, clipped
    /// Same 220 Hz machine with a shifted harmonic balance and an extra 1.25 kHz component. Used only to
    /// exercise the reference comparison in DEBUG simulator runs; it is not a model of any fault.
    case motorVariant

    func sample(at index: Int, sampleRate: Double) -> Float {
        let time = Double(index) / sampleRate
        switch self {
        case .sine(let frequency):
            return Float(0.25 * sin(2 * .pi * frequency * time))
        case .motor:
            let phase = 2 * Double.pi * 220 * time
            return Float(0.22 * sin(phase) + 0.095 * sin(2 * phase) + 0.045 * sin(3 * phase))
        case .motorVariant:
            let phase = 2 * Double.pi * 220 * time
            return Float(0.20 * sin(phase) + 0.06 * sin(2 * phase) + 0.09 * sin(3 * phase)
                         + 0.04 * sin(2 * Double.pi * 1_250 * time))
        case .noise(let seed):
            var bits = UInt64(index) &+ seed &+ 0x9e3779b97f4a7c15
            bits = (bits ^ (bits >> 30)) &* 0xbf58476d1ce4e5b9
            bits = (bits ^ (bits >> 27)) &* 0x94d049bb133111eb
            bits ^= bits >> 31
            return Float(Double(bits >> 40) / 8_388_608 - 1) * 0.20
        case .silence:
            return 0
        case .clipped:
            return index.isMultiple(of: 2) ? 1 : -1
        }
    }
}

/// How the simulator demo generates samples. `.realTime` paces generation by the monotonic clock (the
/// simulator UX). `.samplesPerTick` advances a fixed amount per DSP tick, so results never depend on
/// wall-clock scheduling (tests).
enum DemoPacing: Sendable {
    case realTime
    case samplesPerTick(Int)
}

final class SpectralAccumulator {
    let configuration: SpectrumConfiguration
    let validator: MeasurementQualityValidator
    let targetSamples: Int

    private let fft: FFTProcessor
    private let extractor: AcousticFeatureExtractor
    private var windowSamples: [Float]
    private var frameScratch: [Double]
    private var occupied = 0
    private var sumOfSquares = 0.0
    private var levels = LevelSummary()
    private(set) var silentFrames = 0
    private var clippedSamples = 0
    private var invalidSamples = 0
    private(set) var invalidFrames = 0
    private var frames: [AcousticFrame] = []
    private var liveFrame: AcousticFrame?

    init(sampleRate: Double, duration: Double, validator: MeasurementQualityValidator = .init()) throws {
        configuration = try SpectrumConfiguration(sampleRate: sampleRate)
        guard duration.isFinite, duration > 0, duration <= MeasurementCapture.standardDuration else {
            throw CaptureError.incomplete
        }
        self.validator = validator
        targetSamples = Int((sampleRate * duration).rounded())
        fft = try FFTProcessor(configuration: configuration)
        extractor = AcousticFeatureExtractor(configuration: configuration, sampleRate: sampleRate)
        windowSamples = .init(repeating: 0, count: configuration.fftSize)
        frameScratch = .init(repeating: 0, count: configuration.fftSize)
        frames.reserveCapacity(expectedFrames)
    }

    var isComplete: Bool { levels.frames == targetSamples }
    var processedSamples: Int { levels.frames }
    var validFrames: Int { frames.count }

    private var expectedFrames: Int {
        guard targetSamples >= configuration.fftSize else { return 0 }
        return 1 + (targetSamples - configuration.fftSize) / configuration.hopSize
    }

    func consume(_ samples: UnsafeBufferPointer<Float>) {
        let count = min(samples.count, targetSamples - levels.frames)
        guard count > 0 else { return }
        var chunkEnergy = 0.0
        for index in 0..<count {
            let input = samples[index]
            let value = input.isFinite ? input : 0
            if !input.isFinite { invalidSamples += 1 }
            let magnitude = abs(Double(value))
            if magnitude >= validator.clippingAmplitude { clippedSamples += 1 }
            chunkEnergy += magnitude * magnitude
            levels.peak = max(levels.peak, magnitude)
            windowSamples[occupied] = value
            occupied += 1
            if occupied == configuration.fftSize { processFrame() }
        }
        sumOfSquares += chunkEnergy
        levels.frames += count
        levels.rms = sqrt(sumOfSquares / Double(levels.frames))
        levels.liveRMS = sqrt(chunkEnergy / Double(count))
    }

    private func processFrame() {
        let length = vDSP_Length(configuration.fftSize)
        var energy = 0.0
        var floatPeak: Float = 0
        vDSP_vspdp(windowSamples, 1, &frameScratch, 1, length)
        vDSP_svesqD(frameScratch, 1, &energy, length)
        vDSP_maxmgv(windowSamples, 1, &floatPeak, length)
        let peak = Double(floatPeak)
        let rms = sqrt(energy / Double(configuration.fftSize))
        if LevelSummary.decibels(rms) < validator.silenceDBFS {
            silentFrames += 1
            liveFrame = nil
        } else {
            fft.transform(windowSamples)
            if let frame = extractor.extract(power: fft.power, rms: rms, peak: peak) {
                frames.append(frame)
                liveFrame = frame
            } else {
                invalidFrames += 1
                liveFrame = nil
            }
        }
        // 50 % overlap: keep the newest fftSize − hopSize samples at the front of the window.
        let retained = configuration.fftSize - configuration.hopSize
        let hop = configuration.hopSize
        windowSamples.withUnsafeMutableBufferPointer { window in
            guard let base = window.baseAddress else { return }
            base.update(from: base.advanced(by: hop), count: retained)
        }
        occupied = retained
    }

    /// `stream` describes how the consumed samples arrived. In-process callers keep the default.
    func snapshot(stream: StreamReport = .generated) -> ProcessingSnapshot {
        let spectrum = liveFrame.map { SpectrumSnapshot(configuration: configuration, frame: $0) }
        let failure: CaptureError?
        if let streamFailure = validator.streamFailure(stream) {
            failure = streamFailure
        } else if invalidSamples > 0 {
            failure = .invalidSamples
        } else if !validator.acceptsClipping(clippedSamples, of: expectedFrames * configuration.hopSize) {
            failure = .clipping
        } else {
            failure = nil
        }
        guard failure == nil, isComplete else {
            return ProcessingSnapshot(levels: levels, expectsSpectrum: true, spectrum: spectrum, failure: failure)
        }
        let quality = MeasurementQuality(expectedFrames: expectedFrames, validFrames: frames.count,
                                         silentFrames: silentFrames, droppedSamples: stream.droppedSamples,
                                         clippedSamples: clippedSamples, invalidSamples: invalidSamples,
                                         invalidFrames: invalidFrames, duplicateBuffers: stream.duplicateBuffers,
                                         discontinuities: stream.discontinuities,
                                         timestampIntegrity: stream.integrity)
        do {
            try validator.validate(quality)
            return ProcessingSnapshot(levels: levels, expectsSpectrum: true, spectrum: spectrum, analysis: aggregate(quality))
        } catch {
            return ProcessingSnapshot(levels: levels, expectsSpectrum: true, spectrum: spectrum, failure: error as? CaptureError ?? .incomplete)
        }
    }

    func snapshot(droppedSamples: Int) -> ProcessingSnapshot {
        snapshot(stream: StreamReport(droppedSamples: droppedSamples))
    }

    private func aggregate(_ quality: MeasurementQuality) -> SpectralAnalysis {
        // A positive valid-frame count is enforced by the validator before aggregation.
        var medians = frames[0].features
        var deviations = medians
        for field in AcousticFeatures.fields {
            let values = frames.map { $0.features[keyPath: field] }
            let center = median(values)
            medians[keyPath: field] = center
            deviations[keyPath: field] = median(values.map { abs($0 - center) })
        }
        var bands: [Double] = []
        var bandDeviations: [Double] = []
        for band in 0..<configuration.bandCount {
            let values = frames.map { $0.bandShares[band] }
            let center = median(values)
            bands.append(center)
            bandDeviations.append(median(values.map { abs($0 - center) }))
        }
        return SpectralAnalysis(configuration: configuration, medianBandShares: bands,
                                bandMedianAbsoluteDeviations: bandDeviations, medians: medians,
                                medianAbsoluteDeviations: deviations, quality: quality)
    }

    private func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }
}

struct ProcessingSnapshot: Sendable {
    var levels = LevelSummary()
    var expectsSpectrum = false
    var spectrum: SpectrumSnapshot?
    var analysis: SpectralAnalysis?
    var failure: CaptureError?
    var diagnostics = ProcessingDiagnostics()
}

/// All FFT and aggregation state is confined to one serial timer queue. The published value contains no PCM.
final class AudioProcessingService: @unchecked Sendable {
    /// 2.7 s at 48 kHz, so a briefly overloaded device loses no audio.
    static let ringCapacity = 131_072

    let buffer: PCMBuffer

    private let queue = DispatchQueue(label: "com.machinerywhisper.dsp", qos: .userInitiated)
    private let published = OSAllocatedUnfairLock(initialState: ProcessingSnapshot(expectsSpectrum: true))
    private let accumulator: SpectralAccumulator
    private let timer: DispatchSourceTimer
    private let demo: DemoSignal?
    private let pacing: DemoPacing
    private let sampleRate: Double
    private let clock = HostClock()
    private let startTime = ContinuousClock.now
    private var scratch = Array(repeating: Float.zero, count: 4096)
    private var generated = 0
    private var demoDropped = 0
    private var lastStream: StreamReport
    private var diagnostics = ProcessingDiagnostics()
    private var latencySum = 0.0
    private var latencyCount = 0

    init(sampleRate: Double, duration: Double, demo: DemoSignal? = nil, pacing: DemoPacing = .realTime,
         validator: MeasurementQualityValidator = .init()) throws {
        self.demo = demo
        self.pacing = pacing
        self.sampleRate = sampleRate
        accumulator = try SpectralAccumulator(sampleRate: sampleRate, duration: duration, validator: validator)
        buffer = PCMBuffer(capacity: Self.ringCapacity, target: accumulator.targetSamples, sampleRate: sampleRate)
        lastStream = demo == nil ? .live : .generated
        timer = DispatchSource.makeTimerSource(queue: queue)
        timer.setEventHandler { [weak self] in self?.process() }
        timer.schedule(deadline: .now(), repeating: .milliseconds(10), leeway: .milliseconds(2))
        timer.resume()
    }

    deinit { timer.cancel() }

    func stop() { timer.cancel() }

    func snapshot() -> ProcessingSnapshot { published.withLock { $0 } }

    private func process() {
        let tickStart = HostClock.now()
        let count: Int
        let stream: StreamReport
        var latency: Double?
        if let demo {
            let target: Int
            switch pacing {
            case .realTime:
                let elapsed = startTime.duration(to: .now).components
                let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
                target = min(accumulator.targetSamples, Int(seconds * sampleRate))
            case .samplesPerTick(let step):
                target = min(accumulator.targetSamples, generated + max(1, step))
            }
            let pending = target - generated
            // Mirrors the live ring: a stall longer than its capacity would have lost audio.
            demoDropped += max(0, pending - Self.ringCapacity)
            count = min(pending, scratch.count)
            for index in 0..<count {
                scratch[index] = demo.sample(at: generated + index, sampleRate: sampleRate)
            }
            generated += count
            stream = StreamReport(droppedSamples: demoDropped)
        } else {
            let read = buffer.read(into: &scratch, now: tickStart)
            count = read.count
            stream = read.report
            latency = read.latencySeconds
        }
        guard count > 0 || stream != lastStream else { return }
        lastStream = stream
        scratch.withUnsafeBufferPointer { samples in
            accumulator.consume(UnsafeBufferPointer(start: samples.baseAddress, count: count))
        }
        var snapshot = accumulator.snapshot(stream: stream)
        updateDiagnostics(stream: stream, latency: latency, tickStart: tickStart)
        snapshot.diagnostics = diagnostics
        let latest = snapshot
        published.withLock { $0 = latest }
        if accumulator.isComplete || latest.failure != nil { timer.cancel() }
    }

    private func updateDiagnostics(stream: StreamReport, latency: Double?, tickStart: UInt64) {
        diagnostics.stream = stream
        diagnostics.processedSamples = accumulator.processedSamples
        diagnostics.validFrames = accumulator.validFrames
        diagnostics.silentFrames = accumulator.silentFrames
        diagnostics.invalidFrames = accumulator.invalidFrames
        if let latency {
            latencySum += latency
            latencyCount += 1
            diagnostics.meanLatencyMilliseconds = latencySum / Double(latencyCount) * 1_000
            diagnostics.maxLatencyMilliseconds = max(diagnostics.maxLatencyMilliseconds ?? 0, latency * 1_000)
        }
        let tick = clock.seconds(from: tickStart, to: HostClock.now()) * 1_000
        diagnostics.maxTickMilliseconds = max(diagnostics.maxTickMilliseconds ?? 0, tick)
    }
}
