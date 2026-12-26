import Foundation
import SwiftData
import Testing
@testable import MyApp

@MainActor
struct ProfileManagementTests {
    private func makeContext() throws -> (ModelContainer, FanProfile) {
        let container = try ModelContainer(for: FanProfile.self, configurations: .init(isStoredInMemoryOnly: true))
        let profile = FanProfile(name: "Fan", speed: "2", position: "Desk")
        container.mainContext.insert(profile)
        return (container, profile)
    }

    private func addMeasurement(to profile: FanProfile, in context: ModelContext, isReference: Bool = true) {
        let input = AudioInput(id: "demo", name: "Demo", sampleRate: 48_000, channels: 1, isDemo: true)
        let measurement = LevelMeasurement(result: CaptureResult(input: input, levels: LevelSummary(), duration: 10),
                                           isReference: isReference)
        context.insert(measurement)
        measurement.profile = profile
    }

    @Test func speedIsEditableOnlyBeforeTheFirstMeasurement() throws {
        let (container, profile) = try makeContext()
        #expect(profile.canEditSpeed)
        addMeasurement(to: profile, in: container.mainContext)
        try container.mainContext.save()
        #expect(!profile.canEditSpeed)
    }

    @Test func deletingAProfileDeletesOnlyItsMeasurements() throws {
        let (container, profile) = try makeContext()
        let context = container.mainContext
        let other = FanProfile(name: "Other", speed: "1", position: "Shelf")
        context.insert(other)
        addMeasurement(to: profile, in: context)
        addMeasurement(to: other, in: context)
        try context.save()
        context.deleteAndSave(profile)
        #expect(try context.fetch(FetchDescriptor<FanProfile>()).map(\.name) == ["Other"])
        #expect(try context.fetchCount(FetchDescriptor<LevelMeasurement>()) == 1)
    }

    @Test func deletingAReferenceReopensReferenceCollection() throws {
        let (container, profile) = try makeContext()
        let context = container.mainContext
        for _ in 0..<FanProfile.referenceGoal { addMeasurement(to: profile, in: context) }
        try context.save()
        #expect(profile.referenceCount(isDemo: true) == 3)
        context.deleteAndSave(try #require(profile.measurements.first))
        #expect(profile.referenceCount(isDemo: true) == 2)
    }
}
