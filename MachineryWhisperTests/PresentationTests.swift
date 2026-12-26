import Foundation
import SwiftUI
import Testing
@testable import MyApp

struct PresentationTests {
    private func band(_ reference: Double, _ measured: Double) -> BandComparison.Band {
        .init(id: 0, lowerHz: 600, upperHz: 693, reference: reference, measured: measured)
    }

    @Test func bandDirectionMatchesItsSign() {
        #expect(band(0.03, 0.15).differencePoints > 0)
        #expect(band(0.15, 0.03).differencePoints < 0)
        #expect(band(0.03, 0.15).differenceText.contains("+"))
        #expect(band(0.03, 0.15).rangeText == "600–693 Hz")
    }

    @Test func traceMapsSharesToTheVisibleRange() {
        #expect(SpectrumTrace.fraction(1) == 1)
        #expect(SpectrumTrace.fraction(0) == 0)
        #expect(abs(SpectrumTrace.fraction(0.001) - 0.5) < 1e-9)
    }

    @Test func levelsInterpolateFromTheEmptyState() {
        var step = AnimatableLevels(values: [1, 0.5]) - .zero
        step.scale(by: 0.5)
        #expect((AnimatableLevels.zero + step).values == [0.5, 0.25])
    }
}
