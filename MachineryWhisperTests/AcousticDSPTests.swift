import Foundation
import SwiftData
import Testing
@testable import MyApp

struct AcousticDSPTests {
    @Test(arguments: [44_100.0, 48_000.0], [440.0, 1000.0])
    func toneFrequencyAndCentroid(sampleRate: Double, frequency: Double) throws {
        let frame = try analyze(.sine(frequency), sampleRate: sampleRate)
        let binWidth = sampleRate / 2048
        #expect(abs(frame.features.dominantHz - frequency) < 0.15 * binWidth)
        #expect(abs(frame.features.centroidHz - frequency) < 0.10 * binWidth)
        #expect(abs(frame.features.rmsDBFS - 20 * log10(0.25 / sqrt(2))) < 0.12)
        #expect(abs(frame.features.peakDBFS - 20 * log10(0.25)) < 0.02)
        #expect(abs(frame.features.crestFactor - sqrt(2)) < 0.025)
        #expect(frame.features.flatness < 0.01)
        #expect(abs(frame.bandShares.reduce(0, +) - 1) < 1e-12)
    }

    @Test func fftPowerConservesEnergyAndExcludesDC() throws {
        let configuration = try SpectrumConfiguration(sampleRate: 48_000)
        let fft = try FFTProcessor(configuration: configuration)
        let samples = (0..<2048).map { index in
            Float(0.4 + 0.25 * sin(2 * .pi * 40 * Double(index) / 2048))
        }
        fft.transform(samples)
        #expect(fft.power[0] == 0)
        #expect(abs(fft.power.reduce(0, +) - 0.03125) < 1e-7)
        #expect(abs(fft.power.reduce(0, +) - fft.windowedMeanSquare) < 1e-7)
        let nyquist = (0..<2048).map { $0.isMultiple(of: 2) ? Float(0.25) : -0.25 }
        fft.transform(nyquist)
        #expect(abs(fft.power.reduce(0, +) - 0.0625) < 1e-7)
        #expect(abs(fft.power.reduce(0, +) - fft.windowedMeanSquare) < 1e-7)
    }

    @Test func logarithmicBandMappingAndNyquist() throws {
        let sampleRate = 12_000.0
        let configuration = try SpectrumConfiguration(sampleRate: sampleRate)
        let edges = configuration.bandEdges
        #expect(edges.count == 33)
        #expect(edges[0] == 80)
        #expect(abs(edges[32] - 6000) < 1e-9)
        let ratio = edges[1] / edges[0]
        for index in 1..<32 {
            #expect(abs(edges[index + 1] / edges[index] - ratio) < 1e-12)
        }
        let frequency = sqrt(edges[20] * edges[21])
        let frame = try analyze(.sine(frequency), sampleRate: sampleRate)
        let strongest = try #require(frame.bandShares.indices.max { frame.bandShares[$0] < frame.bandShares[$1] })
        #expect(strongest == 20)
        #expect(frame.bandShares[20] > 0.95)
    }

    @Test func broadbandNoiseIsFlatterThanATone() throws {
        let tone = try analyze(.sine(1000), sampleRate: 48_000)
        let noise = try analyze(.noise(seed: 807), sampleRate: 48_000)
        #expect(noise.features.flatness > 0.43)
        #expect(noise.features.flatness < 0.78)
        #expect(noise.features.flatness > 100 * tone.features.flatness)
    }

    @Test func frameOverlapIsIndependentOfInputBufferBoundaries() throws {
        let whole = try accumulated(.motor, chunks: 48_000)
        let split = try accumulated(.motor, chunks: 319)
        let a = try #require(whole.analysis)
        let b = try #require(split.analysis)
        #expect(a == b)
        #expect(a.quality.validFrames == 45)
        #expect(a.quality.expectedFrames == 45)
        #expect(abs(whole.levels.rms - split.levels.rms) < 1e-14)
        #expect(whole.levels.peak == split.levels.peak)
        #expect(whole.levels.frames == 48_000)
    }

    @Test func qualityRejectsSilenceClippingNonfiniteAndMissingSamples() throws {
        #expect(try accumulated(.silence, chunks: 157).failure == .silence)
        #expect(try accumulated(.clipped, chunks: 157).failure == .clipping)
        let processor = try SpectralAccumulator(sampleRate: 48_000, duration: 1)
        [Float.nan, Float.infinity].withUnsafeBufferPointer { processor.consume($0) }
        #expect(processor.snapshot().failure == .invalidSamples)
        #expect(processor.snapshot(droppedSamples: 1024).failure == .missingBuffers)
        #expect(throws: CaptureError.sampleRate) { try SpectrumConfiguration(sampleRate: .nan) }
        #expect(throws: CaptureError.sampleRate) { try SpectrumConfiguration(sampleRate: 4_000) }
        let quality = MeasurementQuality(expectedFrames: 45, validFrames: 4, silentFrames: 0,
                                         droppedSamples: 0, clippedSamples: 0, invalidSamples: 0, invalidFrames: 0)
        #expect(throws: CaptureError.insufficientFrames) { try MeasurementQualityValidator().validate(quality) }
    }

    @Test func qualityRejectsExcessSilenceDespiteLoudSections() throws {
        let processor = try SpectralAccumulator(sampleRate: 48_000, duration: 1)
        let samples = (0..<48_000).map {
            $0 < 30_000 ? DemoSignal.sine(440).sample(at: $0, sampleRate: 48_000) : 0
        }
        samples.withUnsafeBufferPointer { processor.consume($0) }
        let result = processor.snapshot()
        #expect(LevelSummary.decibels(result.levels.rms) > -25)
        #expect(result.failure == .silence)
    }

    @Test func boundedBufferReportsOverflowAndTimestampGaps() {
        let ring = PCMBuffer(capacity: 4, target: 7)
        let initial: [Float] = [0, 1, 2]
        let next: [Float] = [3, 4, 5, 6]
        var scratch = Array(repeating: Float.zero, count: 2)
        initial.withUnsafeBufferPointer {
            if let base = $0.baseAddress { ring.write(base, count: $0.count, sampleTime: 10) }
        }
        #expect(ring.read(into: &scratch).dropped == 0)
        #expect(scratch == [0, 1])
        next.withUnsafeBufferPointer {
            if let base = $0.baseAddress { ring.write(base, count: $0.count, sampleTime: 13) }
        }
        #expect(ring.read(into: &scratch).dropped == 1)
        #expect(scratch == [2, 3])
        #expect(ring.read(into: &scratch).count == 2)
        #expect(scratch == [4, 5])

        let discontinuous = PCMBuffer(capacity: 8, target: 12)
        initial.withUnsafeBufferPointer {
            if let base = $0.baseAddress { discontinuous.write(base, count: $0.count, sampleTime: 100) }
        }
        next.withUnsafeBufferPointer {
            if let base = $0.baseAddress { discontinuous.write(base, count: $0.count, sampleTime: 106) }
        }
        #expect(discontinuous.read(into: &scratch).dropped > 0)
    }

    @Test func tenSecondPipelineAtHardwareRate() throws {
        let clock = ContinuousClock()
        let sampleRate = 48_000.0
        let processor = try SpectralAccumulator(sampleRate: sampleRate, duration: 10)
        let block = (0..<1024).map { DemoSignal.motor.sample(at: $0, sampleRate: sampleRate) }
        let start = clock.now
        for _ in 0..<469 {
            block.withUnsafeBufferPointer { processor.consume($0) }
        }
        let result = processor.snapshot()
        let elapsed = start.duration(to: clock.now)
        print("DSP 480000 samples and accumulation: \(elapsed)")
        #expect(result.levels.frames == 480_000)
        #expect(result.analysis?.quality.validFrames == 467)
        #expect(result.failure == nil)
    }

    @Test(arguments: [44_100.0, 48_000.0])
    func motorHarmonicsReportFundamental(sampleRate: Double) throws {
        let frame = try analyze(.motor, sampleRate: sampleRate)
        let binWidth = sampleRate / 2048
        #expect(abs(frame.features.dominantHz - 220) < 0.15 * binWidth)
        // Power-weighted mean of 220/440/660 Hz with amplitudes 0.22/0.095/0.045.
        let powers = [0.22, 0.095, 0.045].map { $0 * $0 }
        let expected = zip([220.0, 440, 660], powers).reduce(0) { $0 + $1.0 * $1.1 } / powers.reduce(0, +)
        #expect(abs(frame.features.centroidHz - expected) < 0.25 * binWidth)
    }

    @Test func twoToneCentroidMatchesPowerWeightedMean() throws {
        let sampleRate = 48_000.0
        let binWidth = sampleRate / 2048
        // Bin-centred tones (k = 32 and 96) make Hann leakage symmetric, so the centroid is exact.
        let low = 32 * binWidth, high = 96 * binWidth
        let samples = (0..<2048).map { index -> Float in
            let time = Double(index) / sampleRate
            return Float(0.2 * sin(2 * .pi * low * time) + 0.1 * sin(2 * .pi * high * time))
        }
        let frame = try analyze(samples, sampleRate: sampleRate)
        let expected = (low * 0.04 + high * 0.01) / 0.05
        #expect(abs(frame.features.centroidHz - expected) < 0.5)
        #expect(abs(frame.features.dominantHz - low) < 0.01 * binWidth)
    }

    @Test func parsevalHoldsForBroadbandNoise() throws {
        let configuration = try SpectrumConfiguration(sampleRate: 44_100)
        let fft = try FFTProcessor(configuration: configuration)
        let samples = (0..<2048).map { DemoSignal.noise(seed: 42).sample(at: $0, sampleRate: 44_100) }
        fft.transform(samples)
        let total = fft.power.reduce(0, +)
        #expect(fft.power[0] == 0)
        #expect(total > 0)
        #expect(abs(total - fft.windowedMeanSquare) / total < 1e-5)
    }

    @Test func crestFactorOfSquareAndSine() throws {
        // A 750 Hz square wave at 48 kHz: 64-sample period, amplitude 0.5 → crest factor exactly 1.
        let square = (0..<2048).map { Float(($0 / 32).isMultiple(of: 2) ? 0.5 : -0.5) }
        let frame = try analyze(square, sampleRate: 48_000)
        #expect(abs(frame.features.crestFactor - 1) < 1e-9)
        #expect(abs(frame.features.rmsDBFS - 20 * log10(0.5)) < 1e-9)
        #expect(abs(frame.features.dominantHz - 750) < 0.15 * 48_000 / 2048)
    }

    @Test func extractorRejectsSilenceAndNonfinitePower() throws {
        let configuration = try SpectrumConfiguration(sampleRate: 48_000)
        let extractor = AcousticFeatureExtractor(configuration: configuration, sampleRate: 48_000)
        let silent = Array(repeating: 0.0, count: 1025)
        #expect(extractor.extract(power: silent, rms: 0, peak: 0) == nil)
        var corrupted = silent
        corrupted[100] = 1e-3
        corrupted[200] = .nan
        #expect(extractor.extract(power: corrupted, rms: 0.1, peak: 0.2) == nil)
        corrupted[200] = .infinity
        #expect(extractor.extract(power: corrupted, rms: 0.1, peak: 0.2) == nil)
        corrupted[200] = -1
        #expect(extractor.extract(power: corrupted, rms: 0.1, peak: 0.2) == nil)
        corrupted[200] = 0
        #expect(extractor.extract(power: corrupted, rms: 0.1, peak: 0.2) != nil)
    }

    @Test func partialFinalWindowIsExcluded() throws {
        // 0.05 s at 48 kHz = 2400 samples → exactly one full 2048 window; the 352-sample tail is not analysed.
        let processor = try SpectralAccumulator(sampleRate: 48_000, duration: 0.05,
                                                validator: .init(minimumValidFrames: 1))
        let samples = (0..<2400).map { DemoSignal.sine(1000).sample(at: $0, sampleRate: 48_000) }
        samples.withUnsafeBufferPointer { processor.consume($0) }
        let result = processor.snapshot()
        #expect(result.levels.frames == 2400)
        #expect(result.analysis?.quality.expectedFrames == 1)
        #expect(result.analysis?.quality.validFrames == 1)
    }

    private func analyze(_ samples: [Float], sampleRate: Double) throws -> AcousticFrame {
        let configuration = try SpectrumConfiguration(sampleRate: sampleRate)
        var levels = LevelAnalyzer()
        samples.withUnsafeBufferPointer { levels.consume($0) }
        let fft = try FFTProcessor(configuration: configuration)
        fft.transform(samples)
        let extractor = AcousticFeatureExtractor(configuration: configuration, sampleRate: sampleRate)
        return try #require(extractor.extract(power: fft.power, rms: levels.summary.rms, peak: levels.summary.peak))
    }

    private func analyze(_ signal: DemoSignal, sampleRate: Double) throws -> AcousticFrame {
        let configuration = try SpectrumConfiguration(sampleRate: sampleRate)
        let samples = (0..<configuration.fftSize).map { signal.sample(at: $0, sampleRate: sampleRate) }
        var levels = LevelAnalyzer()
        samples.withUnsafeBufferPointer { levels.consume($0) }
        let fft = try FFTProcessor(configuration: configuration)
        fft.transform(samples)
        let extractor = AcousticFeatureExtractor(configuration: configuration, sampleRate: sampleRate)
        return try #require(extractor.extract(power: fft.power, rms: levels.summary.rms, peak: levels.summary.peak))
    }

    private func accumulated(_ signal: DemoSignal, chunks: Int) throws -> ProcessingSnapshot {
        let sampleRate = 48_000.0
        let processor = try SpectralAccumulator(sampleRate: sampleRate, duration: 1)
        for lower in stride(from: 0, to: 48_000, by: chunks) {
            let samples = (lower..<min(lower + chunks, 48_000)).map { signal.sample(at: $0, sampleRate: sampleRate) }
            samples.withUnsafeBufferPointer { processor.consume($0) }
        }
        return processor.snapshot()
    }
}

@MainActor
struct AcousticPersistenceTests {
    @Test func legacyStoreMigratesAndSpectralFingerprintPersists() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "measurements.store")
        try writeLegacyStore(at: url)
        let identifier = try verifyMigrationAndSaveFingerprint(at: url)

        let reopened = try ModelContainer(for: FanProfile.self, configurations: ModelConfiguration(url: url))
        let profile = try #require(reopened.mainContext.fetch(FetchDescriptor<FanProfile>()).first)
        let measurement = try #require(profile.measurements.first { $0.fingerprint?.id == identifier })
        let fingerprint = try #require(measurement.fingerprint)
        #expect(profile.name == "Old fan")
        #expect(measurement.profile?.persistentModelID == profile.persistentModelID)
        #expect(fingerprint.machineName == profile.name)
        #expect(fingerprint.operatingSpeed == "2")
        #expect(fingerprint.timestamp == measurement.date)
        #expect(fingerprint.analysis.medianBandShares.count == 32)
        #expect(fingerprint.analysis.bandMedianAbsoluteDeviations.count == 32)
        #expect(fingerprint.input.isDemo)
        #expect(profile.referenceCount(isDemo: true) == 1)
        #expect(profile.spectralReferenceCount(isDemo: true) == 1)
        #expect(profile.spectralReferenceCount(isDemo: false) == 0)
    }

    @Test func invalidResultsCannotBecomeReferencesAndOnlyThreeAreCounted() throws {
        let container = try ModelContainer(for: FanProfile.self, configurations: .init(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let profile = FanProfile(name: "Fan", speed: "1", position: "Workbench")
        context.insert(profile)
        let valid = try makeResult()
        var invalid = valid
        invalid.analysis = nil
        #expect(throws: CaptureError.insufficientFrames) { try profile.makeSpectralMeasurement(from: invalid) }
        let analysis = try #require(valid.analysis)
        invalid.analysis = SpectralAnalysis(configuration: analysis.configuration,
                                            medianBandShares: analysis.medianBandShares,
                                            bandMedianAbsoluteDeviations: analysis.bandMedianAbsoluteDeviations,
                                            medians: analysis.medians, medianAbsoluteDeviations: analysis.medianAbsoluteDeviations,
                                            quality: .init(expectedFrames: 467, validFrames: 466, silentFrames: 0,
                                                           droppedSamples: 100, clippedSamples: 0, invalidSamples: 0,
                                                           invalidFrames: 0))
        #expect(throws: CaptureError.missingBuffers) { try profile.makeSpectralMeasurement(from: invalid) }
        #expect(profile.spectralReferenceCount(isDemo: true) == 0)
        for index in 0..<4 {
            let measurement = try profile.makeSpectralMeasurement(from: valid)
            context.insert(measurement)
            measurement.profile = profile
            #expect(measurement.isReference == (index < 3))
            try context.save()
        }
        #expect(profile.spectralReferenceCount(isDemo: true) == 3)
        #expect(profile.spectralReferenceCount(isDemo: false) == 0)
        let other = FanProfile(name: "Other", speed: "1", position: "Workbench")
        context.insert(other)
        #expect(other.spectralReferenceCount(isDemo: true) == 0)
    }

    @Test func demoAndDeviceMeasurementsStayIsolated() throws {
        let container = try ModelContainer(for: FanProfile.self, configurations: .init(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let profile = FanProfile(name: "Fan", speed: "2", position: "Workbench")
        context.insert(profile)
        let demo = try makeResult()
        let device = CaptureResult(input: .init(id: "mic", name: "iPhone Mikrofonu", sampleRate: 48_000,
                                                channels: 1, isDemo: false),
                                   levels: demo.levels, duration: demo.duration, analysis: demo.analysis)
        for result in [demo, device] {
            let measurement = try profile.makeSpectralMeasurement(from: result)
            context.insert(measurement)
            measurement.profile = profile
        }
        try context.save()
        #expect(profile.spectralReferenceCount(isDemo: true) == 1)
        #expect(profile.spectralReferenceCount(isDemo: false) == 1)
        let demoMeasurement = try #require(profile.measurements.first { $0.isDemo })
        #expect(demoMeasurement.fingerprint?.input.isDemo == true)
        #expect(profile.measurements.first { !$0.isDemo }?.fingerprint?.input.isDemo == false)
        // History only shows the data source of the running build (the simulator here, so demo only).
        #expect(profile.history.allSatisfy { $0.isDemo == AudioSource.isDemo })
        #expect(profile.history.count == 1)
        // A different demo source cannot join an existing demo spectral series.
        let otherDemo = AudioInput(id: "demo", name: "Demo", sampleRate: 44_100, channels: 1, isDemo: true)
        #expect(!profile.acceptsSpectralInput(otherDemo))
    }

    @Test func tamperedOrMismatchedFingerprintsAreNotReferences() throws {
        let container = try ModelContainer(for: FanProfile.self, configurations: .init(isStoredInMemoryOnly: true))
        let context = container.mainContext
        let profile = FanProfile(name: "Fan", speed: "1", position: "Workbench")
        context.insert(profile)
        let measurement = try profile.makeSpectralMeasurement(from: makeResult())
        context.insert(measurement)
        measurement.profile = profile
        try context.save()
        #expect(profile.spectralReferenceCount(isDemo: true) == 1)

        // Unknown feature-extraction version.
        measurement.analysisVersion = "spectrum-v0"
        #expect(measurement.fingerprint == nil)
        #expect(profile.spectralReferenceCount(isDemo: true) == 0)
        measurement.analysisVersion = SpectralAnalysis.version

        // Stored metadata disagrees with the fingerprint's input.
        measurement.sampleRate = 44_100
        #expect(measurement.fingerprint == nil)
        measurement.sampleRate = 48_000

        // Corrupted payload.
        let original = measurement.fingerprintData
        measurement.fingerprintData = Data("{}".utf8)
        #expect(measurement.fingerprint == nil)
        #expect(profile.spectralReferenceCount(isDemo: true) == 0)
        measurement.fingerprintData = original

        // A stored fingerprint whose quality fails validation is ignored.
        var fingerprint = try #require(measurement.fingerprint)
        let analysis = fingerprint.analysis
        fingerprint = AcousticFingerprint(
            id: fingerprint.id, timestamp: fingerprint.timestamp, input: fingerprint.input,
            machineName: fingerprint.machineName, operatingSpeed: fingerprint.operatingSpeed,
            duration: fingerprint.duration, version: fingerprint.version,
            analysis: SpectralAnalysis(configuration: analysis.configuration, medianBandShares: analysis.medianBandShares,
                                       bandMedianAbsoluteDeviations: analysis.bandMedianAbsoluteDeviations,
                                       medians: analysis.medians, medianAbsoluteDeviations: analysis.medianAbsoluteDeviations,
                                       quality: .init(expectedFrames: 467, validFrames: 467, silentFrames: 0,
                                                      droppedSamples: 0, clippedSamples: 3_000, invalidSamples: 0,
                                                      invalidFrames: 0, timestampIntegrity: .generated)),
            // Versions and the stored decision are kept, so the rejection comes from the quality itself.
            versions: fingerprint.versions, qualityDecision: fingerprint.qualityDecision)
        measurement.fingerprintData = try JSONEncoder().encode(fingerprint)
        #expect(measurement.fingerprint == nil)
        #expect(profile.spectralReferenceCount(isDemo: true) == 0)
        // The row itself remains visible in history.
        #expect(profile.history.contains { $0.persistentModelID == measurement.persistentModelID })
    }

    private func verifyMigrationAndSaveFingerprint(at url: URL) throws -> UUID {
        let container = try ModelContainer(for: FanProfile.self, configurations: ModelConfiguration(url: url))
        let context = container.mainContext
        let profile = try #require(context.fetch(FetchDescriptor<FanProfile>()).first)
        let old = try #require(profile.measurements.first)
        #expect(old.fingerprint == nil)
        #expect(old.rms == 0.25)
        #expect(old.profile?.persistentModelID == profile.persistentModelID)
        #expect(profile.referenceCount(isDemo: true) == 1)
        #expect(profile.spectralReferenceCount(isDemo: true) == 0)
        let new = try profile.makeSpectralMeasurement(from: makeResult())
        context.insert(new)
        new.profile = profile
        try context.save()
        return try #require(new.fingerprint?.id)
    }

    private func makeResult() throws -> CaptureResult {
        let sampleRate = 48_000.0
        let processor = try SpectralAccumulator(sampleRate: sampleRate, duration: 10)
        let samples = (0..<1024).map { DemoSignal.motor.sample(at: $0, sampleRate: sampleRate) }
        for _ in 0..<469 {
            samples.withUnsafeBufferPointer { processor.consume($0) }
        }
        let snapshot = processor.snapshot()
        let analysis = try #require(snapshot.analysis)
        return CaptureResult(input: .init(id: "demo", name: "Demo", sampleRate: sampleRate,
                                          channels: 1, isDemo: true), levels: snapshot.levels,
                             duration: 10, analysis: analysis)
    }

    private func writeLegacyStore(at url: URL) throws {
        let container = try ModelContainer(for: LegacyModels.FanProfile.self, configurations: ModelConfiguration(url: url))
        let context = container.mainContext
        let profile = LegacyModels.FanProfile(name: "Old fan", speed: "2", position: "Workbench")
        let measurement = LegacyModels.LevelMeasurement()
        context.insert(profile)
        context.insert(measurement)
        measurement.profile = profile
        try context.save()
    }
}

/// Mirrors the shipped Phase 1 schema, including names and the relationship.
private enum LegacyModels {
    @Model final class FanProfile {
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
            self.createdAt = .now
        }
    }

    @Model final class LevelMeasurement {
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

        init() {
            date = .now
            rms = 0.25
            peak = 0.4
            duration = 10
            inputName = "Demo"
            inputID = "demo"
            sampleRate = 8_000
            channels = 1
            analysisVersion = "levels-v1"
            isDemo = true
            isReference = true
        }
    }
}
