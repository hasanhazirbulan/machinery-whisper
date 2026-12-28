import Charts
import SwiftData
import SwiftUI

struct MeasurementDetailView: View {
    let measurement: LevelMeasurement
    let profile: FanProfile
    /// Lets the presenting view drop its own reference before the model is deleted.
    var onDelete: () -> Void = {}

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingDelete = false
    @State private var deleteOnDisappear = false

    private let decimal = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(1))
    private let integer = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0))

    var body: some View {
        let fingerprint = measurement.fingerprint
        MWPage {
            VStack(alignment: .leading, spacing: 6) {
                Text(fingerprint?.machineName ?? profile.name)
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("Speed \(fingerprint?.operatingSpeed ?? profile.speed)")
                Text(measurement.date, format: .dateTime.day().month().year().hour().minute())
                if measurement.isDemo {
                    Label("Simulator demo · Generated sound", systemImage: "waveform")
                }
            }

            if !measurement.isReference, let fingerprint {
                ReferenceComparisonCard(
                    measurement: fingerprint,
                    references: profile.comparableReferences(to: fingerprint)
                )
            }

            QuietNotice(rms: measurement.rms)

            VStack(alignment: .leading, spacing: 14) {
                Text("Duration · \(measurement.duration, format: decimal) s")
                MetricRow(title: "Average level (RMS)",
                          value: Text("\(LevelSummary.decibels(measurement.rms), format: decimal) dBFS"),
                          explanation: "The average effective level of the digital audio signal during the measurement. dBFS is relative to the microphone’s digital maximum.")
                if let analysis = fingerprint?.analysis {
                    MetricRow(title: "Dominant frequency",
                              value: Text("\(analysis.medians.dominantHz, format: integer) Hz"),
                              explanation: "The median of the strongest frequency in each analysis window.")
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MWTheme.surface, in: RoundedRectangle(cornerRadius: 18))

            if let analysis = fingerprint?.analysis {
                SpectrumView(configuration: analysis.configuration, shares: analysis.medianBandShares)
                VStack(alignment: .leading, spacing: 7) {
                    Label("Valid measurement", systemImage: "checkmark.circle").font(.headline)
                    Text("\(analysis.quality.validFrames) of \(analysis.quality.expectedFrames) windows analyzed.")
                    Text("Silent windows: \(analysis.quality.silentFrames)")
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(MWTheme.surface, in: RoundedRectangle(cornerRadius: 18))
                // Same card padding as the metrics card above, so the information buttons line up.
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 12) {
                        MetricRow(title: "Spectral centroid",
                                  value: Text("\(analysis.medians.centroidHz, format: integer) Hz"),
                                  explanation: "The power-weighted average frequency. A higher value means more of the power is at higher frequencies.")
                        MetricRow(title: "Peak level",
                                  value: Text("\(LevelSummary.decibels(measurement.peak), format: decimal) dBFS"),
                                  explanation: "The level of the largest absolute digital sample in the measurement.")
                        MetricRow(title: "Spectral flatness",
                                  // Tonal machines yield values many orders of magnitude below 0.001 (e.g. 1.9e-11),
                                  // which are unreadable as decimals. The exact value stays in the stored fingerprint.
                                  value: analysis.medians.flatness < 0.001
                                      ? Text("< \(0.001, format: .number)")
                                      : Text(analysis.medians.flatness, format: .number.precision(.significantDigits(2))),
                                  explanation: "Values near zero indicate distinct tones. Values near one indicate more evenly spread power.")
                        MetricRow(title: "Crest factor",
                                  value: Text(analysis.medians.crestFactor, format: decimal),
                                  explanation: "The ratio of a window’s largest absolute sample to its RMS value. The median across windows is shown.")
                        sourceLine
                        if let versions = fingerprint?.resolvedVersions {
                            Text("Analysis version · features \(versions.features) · FFT \(versions.fft) · quality \(versions.quality)")
                                .font(.footnote)
                                .foregroundStyle(MWTheme.muted)
                        }
                    }
                    .padding(.top, 12)
                } label: {
                    MWDisclosureLabel(title: "Advanced details")
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(MWTheme.surface, in: RoundedRectangle(cornerRadius: 18))
            } else {
                Label("Older level measurement", systemImage: "clock.arrow.circlepath")
                    .font(.headline)
                Text("This measurement contains only a digital level. It does not count toward your references.")
                    .foregroundStyle(MWTheme.muted)
                Text("Peak \(LevelSummary.decibels(measurement.peak), format: decimal) dBFS")
                sourceLine
            }
        }
        .navigationTitle("Measurement details")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Delete measurement", systemImage: "trash", role: .destructive) { confirmingDelete = true }
            }
        }
        .alert("Delete this measurement?", isPresented: $confirmingDelete) {
            Button("Delete", role: .destructive) {
                deleteOnDisappear = true
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if measurement.isReference {
                Text("This is a reference. If you delete it, you’ll need to take a new one, and earlier comparisons may no longer appear.")
            } else {
                Text("This measurement will be permanently deleted.")
            }
        }
        .onDisappear {
            guard deleteOnDisappear else { return }
            onDelete()
            context.deleteAndSave(measurement)
        }
    }

    /// The demo is already named in the header, so demo rows only show the sample rate here.
    @ViewBuilder private var sourceLine: some View {
        if measurement.isDemo {
            Text("Sample rate · \(measurement.sampleRate, format: .number) Hz")
        } else {
            Text("\(measurement.inputName) · \(measurement.sampleRate, format: .number) Hz")
        }
    }
}

private struct MetricRow: View {
    let title: LocalizedStringResource
    let value: Text
    let explanation: LocalizedStringResource

    @State private var showingInfo = false

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline).foregroundStyle(MWTheme.muted)
                value.font(.headline)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            Button {
                showingInfo = true
            } label: {
                Image(systemName: "info.circle")
                    .font(.title3)
                    // Minimum, not fixed: the glyph grows with Dynamic Type and must not be clipped.
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("About \(String(localized: title))"))
        }
        .alert(Text(title), isPresented: $showingInfo) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(explanation)
        }
    }
}

struct BandComparison {
    struct Band: Identifiable {
        let id: Int
        let lowerHz: Double
        let upperHz: Double
        let reference: Double
        let measured: Double

        var centerHz: Double { (lowerHz * upperHz).squareRoot() }
        var differencePoints: Double { (measured - reference) * 100 }

        var rangeText: String {
            let hz = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0))
            return "\(lowerHz.formatted(hz))–\(upperHz.formatted(hz)) Hz"
        }

        var differenceText: String {
            let points = differencePoints.formatted(.number.sign(strategy: .always()).precision(.fractionLength(1)))
            return String(localized: "\(points) pts")
        }

        var referenceText: String { Self.percent(reference) }
        var measuredText: String { Self.percent(measured) }

        private static func percent(_ share: Double) -> String {
            share.formatted(.percent.precision(.fractionLength(1)))
        }
    }

    let bands: [Band]

    init?(measurement: AcousticFingerprint, references: [AcousticFingerprint]) {
        let eligible = references.filter {
            $0.timestamp <= measurement.timestamp && $0.id != measurement.id
                && $0.isComparable(with: measurement)
        }.sorted {
            if $0.timestamp != $1.timestamp { return $0.timestamp < $1.timestamp }
            return $0.id.uuidString < $1.id.uuidString
        }
        var seen = Set<UUID>()
        let baseline = eligible.filter { seen.insert($0.id).inserted }.prefix(FanProfile.referenceGoal)
        guard baseline.count == FanProfile.referenceGoal else { return nil }
        let edges = measurement.analysis.configuration.bandEdges
        let measured = measurement.analysis.medianBandShares
        let shares = baseline.map { $0.analysis.medianBandShares }
        guard edges.count == measured.count + 1,
              shares.allSatisfy({ $0.count == measured.count }),
              ([measured] + shares).joined().allSatisfy({ $0.isFinite && (0...1).contains($0) })
        else { return nil }
        bands = measured.indices.map { index in
            let ordered = shares.map { $0[index] }.sorted()
            return Band(id: index, lowerHz: edges[index], upperHz: edges[index + 1],
                        reference: ordered[ordered.count / 2], measured: measured[index])
        }
    }

    /// Lower edge of the first band to upper edge of the last band.
    var frequencyRange: ClosedRange<Double> {
        guard let first = bands.first, let last = bands.last, first.lowerHz < last.upperHz else {
            return 80...8_000
        }
        return first.lowerHz...last.upperHz
    }

    var largestDifferences: [Band] {
        Array(bands.filter { abs($0.differencePoints) >= 0.05 }.sorted {
            let lhs = abs($0.differencePoints)
            let rhs = abs($1.differencePoints)
            return lhs == rhs ? $0.id < $1.id : lhs > rhs
        }.prefix(3))
    }
}

/// The answer first: which band's share of the sound changed most, then the other bands, then the chart.
/// Direction is described, never judged: there is no calibrated threshold for "normal".
struct ReferenceComparisonCard: View {
    let measurement: AcousticFingerprint
    let references: [AcousticFingerprint]
    @ScaledMetric(relativeTo: .caption) private var chartHeight: CGFloat = 170
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if let comparison = BandComparison(measurement: measurement, references: references) {
            VStack(alignment: .leading, spacing: 16) {
                headline(comparison)
                if !comparison.largestDifferences.isEmpty { changes(comparison) }
                chart(comparison)
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("No comparison").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                Text("A comparison needs three earlier references taken at the same speed with the same microphone.")
                    .foregroundStyle(MWTheme.muted)
            }
            .mwCard()
        }
    }

    private func headline(_ comparison: BandComparison) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let top = comparison.largestDifferences.first {
                Text("Biggest change").font(.subheadline)
                Text(top.rangeText)
                    .font(.largeTitle.bold())
                    .foregroundStyle(MWTheme.coral)
                Text(top.differencePoints > 0 ? "This range makes up more of the sound." : "This range makes up less of the sound.")
                    .font(.title3.weight(.semibold))
                Text("Reference \(top.referenceText) · Now \(top.measuredText)")
                    .font(.subheadline.monospacedDigit())
            } else {
                Text("No clear difference").font(.largeTitle.bold())
                Text("The frequency distribution looks the same as the reference.").font(.title3.weight(.semibold))
            }
            Text("Small differences can also occur between two measurements of the same fan.")
                .font(.footnote)
                .opacity(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .foregroundStyle(MWTheme.paper)
        .background(MWTheme.ink, in: RoundedRectangle(cornerRadius: 20))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func changes(_ comparison: BandComparison) -> some View {
        let largest = comparison.largestDifferences.map { abs($0.differencePoints) }.max() ?? 1
        return VStack(alignment: .leading, spacing: 14) {
            Text("Ranges that changed most").font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(comparison.largestDifferences) { band in
                BandChangeRow(band: band, largest: largest)
            }
            Text("Points (pts) show how much the range’s percentage share of the total sound changed.")
                .font(.footnote)
                .foregroundStyle(MWTheme.muted)
        }
        .mwCard()
    }

    private func chart(_ comparison: BandComparison) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Sound by frequency").font(.headline).accessibilityAddTraits(.isHeader)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 18) { legend }
                VStack(alignment: .leading, spacing: 6) { legend }
            }
            // The thick measured line is drawn first so the thinner dashed reference stays
            // visible on top where both coincide.
            Chart(comparison.bands) { band in
                LineMark(x: .value("Frequency (Hz)", band.centerHz),
                         y: .value("Energy share (%)", band.measured * 100),
                         series: .value("Measurement", "New measurement"))
                .foregroundStyle(MWTheme.coral)
                .lineStyle(StrokeStyle(lineWidth: 3))
                LineMark(x: .value("Frequency (Hz)", band.centerHz),
                         y: .value("Energy share (%)", band.reference * 100),
                         series: .value("Measurement", "Reference"))
                .foregroundStyle(MWTheme.ink)
                .lineStyle(StrokeStyle(lineWidth: 2, dash: [5, 4]))
            }
            // Limit the log axis to the analysed band range so no empty decade is drawn.
            .chartXScale(domain: comparison.frequencyRange, type: .log)
            .chartXAxis {
                // Fewer ticks at accessibility sizes so "1,000" is not truncated.
                AxisMarks(values: dynamicTypeSize.isAccessibilitySize
                          ? [100, 1_000] : [100, 300, 1_000, 3_000]) {
                    AxisGridLine()
                    AxisTick()
                    AxisValueLabel()
                }
            }
            .chartXAxisLabel("Frequency (Hz)")
            .chartYAxisLabel("Share (%)")
            // Grows with Dynamic Type so larger axis labels do not squeeze the plot area.
            .frame(height: min(chartHeight, 320))
            // The automatic audio graph bins the log axis linearly, which misdescribes the
            // chart; describe it per frequency band instead.
            .accessibilityChartDescriptor(BandComparisonChartDescriptor(comparison: comparison))
            .accessibilityLabel("Energy shares of the reference and the new measurement")
        }
        .mwCard()
    }

    @ViewBuilder private var legend: some View {
        legendItem("New measurement", color: MWTheme.coral, style: StrokeStyle(lineWidth: 3))
        legendItem("Reference", color: MWTheme.ink, style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
    }

    private func legendItem(_ title: LocalizedStringKey, color: Color, style: StrokeStyle) -> some View {
        HStack(spacing: 6) {
            Path { path in
                path.move(to: CGPoint(x: 0, y: 2))
                path.addLine(to: CGPoint(x: 24, y: 2))
            }
            .stroke(color, style: style)
            .frame(width: 24, height: 4)
            .accessibilityHidden(true)
            Text(title).font(.caption).foregroundStyle(MWTheme.muted)
        }
    }
}

/// One changed band: direction icon, range, signed difference and a bar relative to the largest change.
private struct BandChangeRow: View {
    let band: BandComparison.Band
    let largest: Double

    var body: some View {
        let increased = band.differencePoints > 0
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { icon(increased); range; Spacer(minLength: 8); difference }
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 10) { icon(increased); range }
                    difference
                }
            }
            GeometryReader { geometry in
                Capsule().fill(increased ? MWTheme.coral : MWTheme.ink)
                    .frame(width: max(4, geometry.size.width * abs(band.differencePoints) / max(largest, .ulpOfOne)))
            }
            .frame(height: 6)
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(band.rangeText))
        .accessibilityValue(Text("\(increased ? String(localized: "Increased") : String(localized: "Decreased")), \(band.differenceText)"))
    }

    private func icon(_ increased: Bool) -> some View {
        Image(systemName: increased ? "arrow.up" : "arrow.down").font(.subheadline.bold())
    }

    private var range: some View { Text(band.rangeText).font(.body.weight(.medium)) }
    private var difference: some View { Text(band.differenceText).font(.body.monospacedDigit().bold()) }
}

/// VoiceOver audio graph for `ReferenceComparisonCard`: one category per frequency band, so the
/// description follows the band order shown on the logarithmic axis.
struct BandComparisonChartDescriptor: AXChartDescriptorRepresentable {
    let comparison: BandComparison

    func makeChartDescriptor() -> AXChartDescriptor {
        let hz = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0))
        let labels = comparison.bands.map {
            "\($0.lowerHz.formatted(hz))–\($0.upperHz.formatted(hz)) Hz"
        }
        let percent = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(1))
        let maxShare = comparison.bands.map { max($0.reference, $0.measured) * 100 }.max() ?? 100
        let xAxis = AXCategoricalDataAxisDescriptor(title: String(localized: "Frequency band"),
                                                    categoryOrder: labels)
        let yAxis = AXNumericDataAxisDescriptor(title: String(localized: "Energy share (%)"),
                                                range: 0...max(maxShare, 1),
                                                gridlinePositions: []) { "\($0.formatted(percent))%" }
        let reference = AXDataSeriesDescriptor(
            name: String(localized: "Reference"), isContinuous: true,
            dataPoints: zip(labels, comparison.bands).map { AXDataPoint(x: $0, y: $1.reference * 100) })
        let measured = AXDataSeriesDescriptor(
            name: String(localized: "New measurement"), isContinuous: true,
            dataPoints: zip(labels, comparison.bands).map { AXDataPoint(x: $0, y: $1.measured * 100) })
        return AXChartDescriptor(title: String(localized: "Energy shares of the reference and the new measurement"),
                                 summary: nil, xAxis: xAxis, yAxis: yAxis, additionalAxes: [],
                                 series: [reference, measured])
    }
}
