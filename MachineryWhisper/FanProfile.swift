import Foundation
import os
import SwiftData

@Model
final class FanProfile {
    var name: String
    var speed: String
    var position: String
    var createdAt: Date
    @Relationship(deleteRule: .cascade, inverse: \LevelMeasurement.profile)
    var measurements: [LevelMeasurement] = []

    init(name: String, speed: String, position: String) {
        self.name = name
        self.speed = speed
        self.position = position
        createdAt = .now
    }

    static let referenceGoal = 3

    var canEditSpeed: Bool { measurements.isEmpty }

    var history: [LevelMeasurement] {
        measurements.filter { $0.isDemo == AudioSource.isDemo }.sorted { $0.date > $1.date }
    }

    var referenceCount: Int {
        referenceCount(isDemo: AudioSource.isDemo)
    }

    /// Phase 1 level-only references. Kept separate from spectral progress.
    func referenceCount(isDemo: Bool) -> Int {
        measurements.filter {
            $0.isDemo == isDemo && $0.isReference && $0.analysisVersion == LevelMeasurement.currentVersion
        }.count
    }

    var spectralReferenceCount: Int {
        spectralReferenceCount(isDemo: AudioSource.isDemo)
    }

    func spectralReferenceCount(isDemo: Bool) -> Int {
        spectralReferences(isDemo: isDemo).count
    }

    /// Valid spectral references for this profile's speed, produced by this build's feature and FFT versions.
    /// References from an older extraction stay in history but no longer count, so a new series is collected.
    func spectralReferences(isDemo: Bool) -> [AcousticFingerprint] {
        measurements.compactMap { measurement in
            guard measurement.isDemo == isDemo, measurement.isReference, let fingerprint = measurement.fingerprint,
                  fingerprint.operatingSpeed == speed, fingerprint.matchesCurrentExtraction else { return nil }
            return fingerprint
        }
    }

    /// References that may be compared with `fingerprint`: identical versions, FFT configuration, sample rate,
    /// input, data source and speed. Incompatible fingerprints are never mixed.
    func comparableReferences(to fingerprint: AcousticFingerprint) -> [AcousticFingerprint] {
        guard let compatibility = fingerprint.compatibility else { return [] }
        return spectralReferences(isDemo: fingerprint.input.isDemo).filter {
            $0.id != fingerprint.id && $0.compatibility == compatibility
        }
    }

    func acceptsSpectralInput(_ input: AudioInput) -> Bool {
        // The Phase 1 simulator used an 8 kHz source. Its recordings stay in demo history.
        if input.isDemo {
            return measurements.filter { $0.isDemo && $0.fingerprintData != nil }.allSatisfy {
                $0.inputID == input.id && $0.sampleRate == input.sampleRate && $0.channels == input.channels
            }
        }
        return accepts(input)
    }

    func makeSpectralMeasurement(from result: CaptureResult) throws -> LevelMeasurement {
        guard let analysis = result.analysis else { throw CaptureError.insufficientFrames }
        guard acceptsSpectralInput(result.input) else { throw CaptureError.profileInput }
        guard result.input.isDemo || ProcessingFormat.supportedSampleRates.contains(result.input.sampleRate) else {
            throw CaptureError.sampleRate
        }
        let policy = MeasurementQualityValidator.current
        try policy.validate(analysis.quality)
        let measurement = LevelMeasurement(result: result,
                                           isReference: spectralReferenceCount(isDemo: result.input.isDemo) < Self.referenceGoal)
        let fingerprint = AcousticFingerprint(id: UUID(), timestamp: measurement.date, input: result.input,
                                              machineName: name, operatingSpeed: speed, duration: result.duration,
                                              version: SpectralAnalysis.version, analysis: analysis,
                                              versions: .current,
                                              qualityDecision: QualityDecision(accepted: true, policy: policy))
        measurement.fingerprintData = try JSONEncoder().encode(fingerprint)
        measurement.analysisVersion = fingerprint.version
        return measurement
    }

    func accepts(_ input: AudioInput) -> Bool {
        measurements.filter { $0.isDemo == input.isDemo }.allSatisfy {
            $0.inputID == input.id && $0.sampleRate == input.sampleRate && $0.channels == input.channels
        }
    }
}

@Model
final class LevelMeasurement {
    static let currentVersion = "levels-v1"

    var date: Date
    var rms: Double
    var peak: Double
    var duration: Double
    var inputName: String
    var inputID: String
    var sampleRate: Double
    var channels: Int
    var analysisVersion: String
    var isDemo: Bool
    var isReference: Bool
    var profile: FanProfile?
    // The sole schema change is additive and optional, allowing a lightweight in-place migration.
    var fingerprintData: Data?

    /// The decoded fingerprint if it is consistent with this row. Decoding is served from `FingerprintCache`,
    /// so SwiftUI re-renders do not repeatedly parse JSON.
    var fingerprint: AcousticFingerprint? {
        guard SpectralAnalysis.knownVersions[analysisVersion] != nil, let fingerprintData,
              let value = FingerprintCache.shared.fingerprint(for: fingerprintData),
              value.version == analysisVersion, value.input.isDemo == isDemo,
              value.input.id == inputID, value.input.sampleRate == sampleRate,
              value.input.channels == channels else { return nil }
        return value
    }

    init(result: CaptureResult, isReference: Bool) {
        date = .now
        rms = result.levels.rms
        peak = result.levels.peak
        duration = result.duration
        inputName = result.input.name
        inputID = result.input.id
        sampleRate = result.input.sampleRate
        channels = result.input.channels
        analysisVersion = Self.currentVersion
        isDemo = result.input.isDemo
        self.isReference = isReference
    }
}

/// Bounded, content-addressed cache of decoded and consistency-checked fingerprints.
///
/// The key is the stored JSON itself, so a changed payload can never return a stale value (updates), and
/// entries of deleted rows are simply never requested again and age out (deletion). Row-level metadata checks
/// stay in `LevelMeasurement.fingerprint`, because they depend on fields outside the payload.
/// Least-recently-used entries are evicted beyond `capacity`. Failed decodes are cached as well.
final class FingerprintCache: Sendable {
    struct Statistics: Equatable, Sendable {
        var hits = 0
        var decodes = 0
        var evictions = 0
        var count = 0
    }

    private struct Entry {
        let value: AcousticFingerprint?
        var lastUse: UInt64
    }

    private struct State {
        var entries: [Data: Entry] = [:]
        var tick: UInt64 = 0
        var statistics = Statistics()
    }

    static let shared = FingerprintCache(capacity: 512)

    let capacity: Int
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(capacity: Int) {
        self.capacity = max(1, capacity)
    }

    func fingerprint(for data: Data) -> AcousticFingerprint? {
        if let cached = state.withLock({ state -> Entry? in
            state.tick += 1
            guard var entry = state.entries[data] else { return nil }
            entry.lastUse = state.tick
            state.entries[data] = entry
            state.statistics.hits += 1
            return entry
        }) {
            return cached.value
        }
        // Decoding happens outside the lock; a concurrent duplicate decode is harmless.
        let decoded = (try? JSONDecoder().decode(AcousticFingerprint.self, from: data)).flatMap { $0.isConsistent ? $0 : nil }
        state.withLock { state in
            state.tick += 1
            state.statistics.decodes += 1
            state.entries[data] = Entry(value: decoded, lastUse: state.tick)
            while state.entries.count > capacity,
                  let oldest = state.entries.min(by: { $0.value.lastUse < $1.value.lastUse })?.key {
                state.entries.removeValue(forKey: oldest)
                state.statistics.evictions += 1
            }
            state.statistics.count = state.entries.count
        }
        return decoded
    }

    var statistics: Statistics { state.withLock { $0.statistics } }

    func removeAll() {
        state.withLock { $0 = State() }
    }
}
