import Accelerate
import Foundation

struct SpectrumConfiguration: Codable, Hashable, Sendable {
    let fftSize: Int
    let hopSize: Int
    let lowerHz: Double
    let upperHz: Double
    let bandCount: Int
    let window: String

    init(sampleRate: Double) throws {
        guard sampleRate.isFinite, (8_000...192_000).contains(sampleRate) else {
            throw CaptureError.sampleRate
        }
        fftSize = 2048
        hopSize = 1024
        lowerHz = 80
        upperHz = min(8_000, sampleRate / 2)
        bandCount = 32
        window = "hann-periodic"
    }

    var bandEdges: [Double] {
        (0...bandCount).map { index in
            lowerHz * pow(upperHz / lowerHz, Double(index) / Double(bandCount))
        }
    }
}

final class FFTProcessor {
    private let setup: FFTSetup
    private let logSize: vDSP_Length
    private let window: [Float]
    private let powerScale: Double
    private var real: [Float]
    private var imaginary: [Float]
    private var magnitudes: [Float]
    private var precise: [Double]
    private(set) var power: [Double]
    private(set) var windowedMeanSquare = 0.0

    init(configuration: SpectrumConfiguration) throws {
        let size = configuration.fftSize
        let logSize = vDSP_Length(size.trailingZeroBitCount)
        guard let setup = vDSP_create_fftsetup(logSize, FFTRadix(kFFTRadix2)) else {
            throw CaptureError.incomplete
        }
        self.setup = setup
        self.logSize = logSize
        window = (0..<size).map { Float(0.5 - 0.5 * cos(2 * .pi * Double($0) / Double(size))) }
        let sumOfSquares = window.reduce(0.0) { $0 + Double($1) * Double($1) }
        powerScale = 1 / (Double(size) * sumOfSquares)
        real = .init(repeating: 0, count: size)
        imaginary = .init(repeating: 0, count: size)
        magnitudes = .init(repeating: 0, count: size / 2 + 1)
        precise = .init(repeating: 0, count: size)
        power = .init(repeating: 0, count: size / 2 + 1)
    }

    deinit { vDSP_destroy_fftsetup(setup) }

    /// Writes the one-sided, DC-free power spectrum of exactly `fftSize` samples into `power`.
    /// All work buffers are preallocated; the call performs no heap allocation.
    func transform(_ samples: [Float]) {
        let size = window.count
        let length = vDSP_Length(size)
        precondition(samples.count >= size, "FFT input is shorter than the configured frame")
        let bins = vDSP_Length(size / 2 + 1)
        var mean: Float = 0
        vDSP_meanv(samples, 1, &mean, length)
        var negativeMean = -mean
        var windowedEnergy = 0.0
        var windowedSum = 0.0
        real.withUnsafeMutableBufferPointer { realBuffer in
            imaginary.withUnsafeMutableBufferPointer { imaginaryBuffer in
                guard let re = realBuffer.baseAddress, let im = imaginaryBuffer.baseAddress else { return }
                // re = (x − mean) · w, im = 0
                vDSP_vsadd(samples, 1, &negativeMean, re, 1, length)
                vDSP_vmul(re, 1, window, 1, re, 1, length)
                vDSP_vclr(im, 1, length)
                // Energy sums use double precision to keep the Parseval identity stable.
                vDSP_vspdp(re, 1, &precise, 1, length)
                vDSP_svesqD(precise, 1, &windowedEnergy, length)
                vDSP_sveD(precise, 1, &windowedSum, length)
                var split = DSPSplitComplex(realp: re, imagp: im)
                vDSP_fft_zip(setup, &split, 1, logSize, FFTDirection(FFT_FORWARD))
                // |X[k]|² for k = 0…N/2 in one vectorized pass.
                vDSP_zvmags(&split, 1, &magnitudes, 1, bins)
            }
        }
        // DC is excluded from the output, including the DC introduced by windowing.
        windowedMeanSquare = max(0, (windowedEnergy - windowedSum * windowedSum / Double(size))
                                 * Double(size) * powerScale)
        // One-sided scaling: interior bins ×2, Nyquist ×1, DC removed.
        var interiorScale = 2 * powerScale
        power.withUnsafeMutableBufferPointer { output in
            guard let base = output.baseAddress else { return }
            vDSP_vspdp(magnitudes, 1, base, 1, bins)
            vDSP_vsmulD(base, 1, &interiorScale, base, 1, bins)
        }
        power[size / 2] = Double(magnitudes[size / 2]) * powerScale
        power[0] = 0
    }
}

struct AcousticFeatures: Codable, Equatable, Sendable {
    var dominantHz: Double
    var rmsDBFS: Double
    var peakDBFS: Double
    var centroidHz: Double
    var flatness: Double
    var crestFactor: Double

    static let fields: [WritableKeyPath<Self, Double>] = [
        \.dominantHz, \.rmsDBFS, \.peakDBFS, \.centroidHz, \.flatness, \.crestFactor
    ]
}

struct AcousticFrame: Sendable {
    let features: AcousticFeatures
    let bandShares: [Double]
}

struct AcousticFeatureExtractor {
    static let energyFloor = 1e-24

    private struct BandWeight {
        let band: Int
        let fraction: Double
    }

    private struct Bin {
        let index: Int
        let frequency: Double
        let fraction: Double
        let weights: [BandWeight]
    }

    let configuration: SpectrumConfiguration
    let binWidth: Double
    private let bins: [Bin]

    init(configuration: SpectrumConfiguration, sampleRate: Double) {
        self.configuration = configuration
        let width = sampleRate / Double(configuration.fftSize)
        binWidth = width
        let edges = configuration.bandEdges
        bins = (1...configuration.fftSize / 2).compactMap { bin in
            let frequency = Double(bin) * width
            let low = frequency - width / 2
            let high = min(sampleRate / 2, frequency + width / 2)
            let weights = (0..<configuration.bandCount).compactMap { band -> BandWeight? in
                let intersection = min(high, edges[band + 1]) - max(low, edges[band])
                guard intersection > 0 else { return nil }
                return BandWeight(band: band, fraction: intersection / (high - low))
            }
            guard !weights.isEmpty else { return nil }
            return Bin(index: bin, frequency: min(configuration.upperHz, max(configuration.lowerHz, frequency)),
                       fraction: weights.reduce(0) { $0 + $1.fraction }, weights: weights)
        }
    }

    func extract(power: [Double], rms: Double, peak: Double) -> AcousticFrame? {
        var shares = Array(repeating: 0.0, count: configuration.bandCount)
        var total = 0.0
        var weightedHz = 0.0
        var flatnessPower = 0.0
        var flatnessLog = 0.0
        var flatnessWeight = 0.0
        var strongestBin = 0
        var strongestPower = 0.0
        for bin in bins {
            let value = power[bin.index]
            guard value.isFinite, value >= 0 else { return nil }
            let inBand = value * bin.fraction
            total += inBand
            weightedHz += inBand * bin.frequency
            flatnessWeight += bin.fraction
            let safePower = max(value, Self.energyFloor)
            flatnessPower += safePower * bin.fraction
            flatnessLog += log(safePower) * bin.fraction
            if inBand > strongestPower {
                strongestPower = inBand
                strongestBin = bin.index
            }
            for weight in bin.weights {
                shares[weight.band] += value * weight.fraction
            }
        }
        guard total.isFinite, total > Self.energyFloor, flatnessWeight > 0 else { return nil }
        let offset = interpolatedOffset(power: power, bin: strongestBin)
        let dominantHz = min(configuration.upperHz, max(configuration.lowerHz, (Double(strongestBin) + offset) * binWidth))
        let flatness = exp(flatnessLog / flatnessWeight) / (flatnessPower / flatnessWeight)
        let features = AcousticFeatures(dominantHz: dominantHz, rmsDBFS: LevelSummary.decibels(rms),
                                        peakDBFS: LevelSummary.decibels(peak), centroidHz: weightedHz / total,
                                        flatness: min(1, max(0, flatness)), crestFactor: peak / rms)
        guard AcousticFeatures.fields.allSatisfy({ features[keyPath: $0].isFinite }) else { return nil }
        return AcousticFrame(features: features, bandShares: shares.map { $0 / total })
    }

    private func interpolatedOffset(power: [Double], bin: Int) -> Double {
        guard bin > 1, bin + 1 < power.count else { return 0 }
        let left = log(max(power[bin - 1], Self.energyFloor))
        let center = log(max(power[bin], Self.energyFloor))
        let right = log(max(power[bin + 1], Self.energyFloor))
        let denominator = left - 2 * center + right
        guard denominator < -1e-12 else { return 0 }
        return min(0.5, max(-0.5, 0.5 * (left - right) / denominator))
    }
}

struct MeasurementQuality: Codable, Equatable, Sendable {
    let expectedFrames: Int
    let validFrames: Int
    let silentFrames: Int
    let droppedSamples: Int
    let clippedSamples: Int
    let invalidSamples: Int
    let invalidFrames: Int
    // Added in schema 2 (Phase 2.1). Optional so Phase 2 JSON keeps decoding unchanged.
    var duplicateBuffers: Int? = nil
    var discontinuities: Int? = nil
    var timestampIntegrity: TimestampIntegrity? = nil

    var validFraction: Double { expectedFrames > 0 ? Double(validFrames) / Double(expectedFrames) : 0 }
}

/// A versioned, configurable quality policy. Every stored fingerprint records the policy that accepted it.
/// Historical fingerprints are always re-checked with their *own* policy version, never with `current`,
/// so changing thresholds can never silently reinterpret existing measurements.
///
/// Provisional thresholds (require real-device calibration): `silenceDBFS`, `maximumSilentFraction`,
/// `minimumValidFraction`, `minimumValidFrames`, `maximumDuplicateBuffers`, `maximumClippedFraction`. `clippingAmplitude` follows from
/// the Float32 full-scale definition and is not expected to change.
struct MeasurementQualityValidator: Codable, Equatable, Sendable {
    var version = 3
    /// Low enough for a quiet fan: measurement mode applies no automatic gain, so readings are low.
    var silenceDBFS = -75.0
    var clippingAmplitude = 0.999
    var maximumSilentFraction = 0.20
    var minimumValidFraction = 0.80
    var minimumValidFrames = 8
    var maximumDuplicateBuffers = 0
    var requiresVerifiedTimestamps = true
    /// Added in version 3. Lets a short knock pass, since medians over all windows ignore it.
    /// `nil` (versions 1 and 2) allows no clipped sample.
    var maximumClippedFraction: Double? = 0.001

    /// Phase 2 policy, frozen. Its thresholds equal version 2; it predates stream-integrity checks.
    static let phase2 = MeasurementQualityValidator(version: 1, silenceDBFS: -60, requiresVerifiedTimestamps: false,
                                                    maximumClippedFraction: nil)
    /// Phase 2.1 policy, frozen: adds discontinuity, duplicate-buffer and timestamp-integrity requirements.
    static let phase21 = MeasurementQualityValidator(version: 2, silenceDBFS: -60, maximumClippedFraction: nil)
    /// Version 3: accepts quieter sound and brief clipping.
    static let current = MeasurementQualityValidator()

    /// Registry of every policy ever used to accept a stored fingerprint. Entries must never be edited;
    /// a threshold change requires a new version.
    static func policy(version: Int) -> MeasurementQualityValidator? {
        [phase2, phase21, current].first { $0.version == version }
    }

    func acceptsClipping(_ clippedSamples: Int, of totalSamples: Int) -> Bool {
        Double(clippedSamples) <= (maximumClippedFraction ?? 0) * Double(totalSamples)
    }

    /// Stream failures that can be decided while recording, so the user is not kept waiting for a lost measurement.
    func streamFailure(_ stream: StreamReport) -> CaptureError? {
        if stream.formatChanged { return .formatChanged }
        if stream.discontinuities > 0 || stream.duplicateBuffers > maximumDuplicateBuffers { return .discontinuity }
        if stream.droppedSamples > 0 { return .missingBuffers }
        if requiresVerifiedTimestamps, stream.integrity == .unverified { return .timestampUnavailable }
        return nil
    }

    func validate(_ quality: MeasurementQuality) throws {
        if quality.droppedSamples > 0 { throw CaptureError.missingBuffers }
        if (quality.discontinuities ?? 0) > 0 || (quality.duplicateBuffers ?? 0) > maximumDuplicateBuffers {
            throw CaptureError.discontinuity
        }
        if quality.invalidSamples > 0 || quality.invalidFrames > 0 { throw CaptureError.invalidSamples }
        // Windows advance by half their length, so the hop count approximates the recorded samples.
        if !acceptsClipping(quality.clippedSamples, of: quality.expectedFrames * 1024) { throw CaptureError.clipping }
        let silentFraction = Double(quality.silentFrames) / Double(max(1, quality.expectedFrames))
        if silentFraction > maximumSilentFraction { throw CaptureError.silence }
        if quality.validFrames < max(1, minimumValidFrames) || quality.validFraction < minimumValidFraction {
            throw CaptureError.insufficientFrames
        }
        if requiresVerifiedTimestamps, (quality.timestampIntegrity ?? .unverified) == .unverified {
            throw CaptureError.timestampUnavailable
        }
    }
}

/// Independent version numbers for each part that defines what a fingerprint means.
///
/// - `schema`: fingerprint JSON layout (1 = Phase 2, 2 = adds versions and stored quality decision).
/// - `features`: feature-extraction algorithm (formulas in DSP.md).
/// - `fft`: FFT/windowing/band-layout rules (N, hop, window, band edge formula, normalisation).
/// - `quality`: quality policy version (see `MeasurementQualityValidator.policy(version:)`).
struct AnalysisVersions: Codable, Hashable, Sendable {
    var schema: Int
    var features: Int
    var fft: Int
    var quality: Int

    static let current = AnalysisVersions(schema: 2, features: 1, fft: 1,
                                          quality: MeasurementQualityValidator.current.version)
    /// Implied by Phase 2 fingerprints, which stored no explicit versions.
    static let phase2 = AnalysisVersions(schema: 1, features: 1, fft: 1, quality: 1)

    static let supportedSchemas: Set<Int> = [1, 2]
    static let supportedFeatures: Set<Int> = [1]
    static let supportedFFT: Set<Int> = [1]

    var isSupported: Bool {
        Self.supportedSchemas.contains(schema) && Self.supportedFeatures.contains(features)
            && Self.supportedFFT.contains(fft) && MeasurementQualityValidator.policy(version: quality) != nil
    }
}

/// The quality decision recorded when the fingerprint was created, with the exact policy that made it.
struct QualityDecision: Codable, Equatable, Sendable {
    let accepted: Bool
    let policy: MeasurementQualityValidator
    var rejection: CaptureError? = nil
}

struct SpectralAnalysis: Codable, Equatable, Sendable {
    /// Version tag written by this build. Stored alongside the row as `LevelMeasurement.analysisVersion`.
    static let version = "spectrum-v2"
    /// Every tag this build can read. Phase 2 rows keep `spectrum-v1` and remain valid.
    static let knownVersions: [String: Int] = ["spectrum-v1": 1, "spectrum-v2": 2]

    let configuration: SpectrumConfiguration
    let medianBandShares: [Double]
    let bandMedianAbsoluteDeviations: [Double]
    let medians: AcousticFeatures
    let medianAbsoluteDeviations: AcousticFeatures
    let quality: MeasurementQuality
}

/// Two fingerprints may only be compared when every field here is equal.
struct FingerprintCompatibility: Hashable, Sendable {
    let features: Int
    let fft: Int
    let configuration: SpectrumConfiguration
    let sampleRate: Double
    let inputID: String
    let channels: Int
    let isDemo: Bool
    let operatingSpeed: String
}

struct AcousticFingerprint: Codable, Equatable, Sendable {
    let id: UUID
    let timestamp: Date
    let input: AudioInput
    let machineName: String
    let operatingSpeed: String
    let duration: Double
    let version: String
    let analysis: SpectralAnalysis
    // Schema 2 fields. Absent in Phase 2 (schema 1) JSON.
    var versions: AnalysisVersions? = nil
    var qualityDecision: QualityDecision? = nil

    /// Explicit versions, or the versions implied by a Phase 2 fingerprint. `nil` if inconsistent.
    var resolvedVersions: AnalysisVersions? {
        switch (SpectralAnalysis.knownVersions[version], versions) {
        case (1?, nil): .phase2
        case (let schema?, let explicit?) where explicit.schema == schema && schema >= 2: explicit
        default: nil
        }
    }

    var compatibility: FingerprintCompatibility? {
        guard let versions = resolvedVersions else { return nil }
        return FingerprintCompatibility(features: versions.features, fft: versions.fft,
                                        configuration: analysis.configuration, sampleRate: input.sampleRate,
                                        inputID: input.id, channels: input.channels, isDemo: input.isDemo,
                                        operatingSpeed: operatingSpeed)
    }

    /// Whether this fingerprint was produced by the feature and FFT versions of this build.
    var matchesCurrentExtraction: Bool {
        guard let versions = resolvedVersions else { return false }
        return versions.features == AnalysisVersions.current.features && versions.fft == AnalysisVersions.current.fft
    }

    func isComparable(with other: AcousticFingerprint) -> Bool {
        guard let compatibility else { return false }
        return compatibility == other.compatibility
    }

    /// Structural and quality consistency, judged with the policy recorded at creation time.
    /// Detects corruption or tampering without reinterpreting history under newer thresholds.
    var isConsistent: Bool {
        guard let versions = resolvedVersions, versions.isSupported,
              analysis.medianBandShares.count == analysis.configuration.bandCount,
              analysis.bandMedianAbsoluteDeviations.count == analysis.configuration.bandCount,
              let policy = MeasurementQualityValidator.policy(version: versions.quality) else { return false }
        if versions.schema >= 2 {
            guard let decision = qualityDecision, decision.accepted, decision.policy == policy else { return false }
        }
        return (try? policy.validate(analysis.quality)) != nil
    }
}

struct SpectrumSnapshot: Sendable {
    let configuration: SpectrumConfiguration
    let frame: AcousticFrame
}
