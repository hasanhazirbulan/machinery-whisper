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
                Text("Kademe \(fingerprint?.operatingSpeed ?? profile.speed)")
                Text(measurement.date, format: .dateTime.day().month().year().hour().minute())
                if measurement.isDemo {
                    Label("Simülatör demosu · Yapay ses", systemImage: "waveform")
                }
            }

            if !measurement.isReference, let fingerprint {
                ReferenceComparisonCard(
                    measurement: fingerprint,
                    references: profile.comparableReferences(to: fingerprint)
                )
            }

            VStack(alignment: .leading, spacing: 14) {
                Text("Süre · \(measurement.duration, format: decimal) sn")
                MetricRow(title: "Ortalama seviye (RMS)",
                          value: Text("\(LevelSummary.decibels(measurement.rms), format: decimal) dBFS"),
                          explanation: "Ölçüm boyunca dijital ses sinyalinin ortalama etkin seviyesi. dBFS, mikrofonun dijital üst sınırına göre hesaplanır.")
                if let analysis = fingerprint?.analysis {
                    MetricRow(title: "Baskın frekans",
                              value: Text("\(analysis.medians.dominantHz, format: integer) Hz"),
                              explanation: "Her pencerenin en güçlü frekansının ölçüm boyunca ortancası.")
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MWTheme.surface, in: RoundedRectangle(cornerRadius: 18))

            if let analysis = fingerprint?.analysis {
                SpectrumView(configuration: analysis.configuration, shares: analysis.medianBandShares)
                VStack(alignment: .leading, spacing: 7) {
                    Label("Ölçüm geçerli", systemImage: "checkmark.circle").font(.headline)
                    Text("\(analysis.quality.validFrames) / \(analysis.quality.expectedFrames) pencere analiz edildi.")
                    Text("Sessiz pencere sayısı: \(analysis.quality.silentFrames)")
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(MWTheme.surface, in: RoundedRectangle(cornerRadius: 18))
                // Same card padding as the metrics card above, so the information buttons line up.
                DisclosureGroup {
                    VStack(alignment: .leading, spacing: 12) {
                        MetricRow(title: "Spektral ağırlık merkezi",
                                  value: Text("\(analysis.medians.centroidHz, format: integer) Hz"),
                                  explanation: "Gücün frekanslar boyunca ağırlıklı ortalaması. Yüksek değer, gücün daha yüksek frekanslarda toplandığını gösterir.")
                        MetricRow(title: "Tepe seviye",
                                  value: Text("\(LevelSummary.decibels(measurement.peak), format: decimal) dBFS"),
                                  explanation: "Ölçümdeki en büyük mutlak dijital örnek seviyesi.")
                        MetricRow(title: "Spektral düzlük",
                                  // Tonal machines yield values many orders of magnitude below 0.001 (e.g. 1.9e-11),
                                  // which are unreadable as decimals. The exact value stays in the stored fingerprint.
                                  value: analysis.medians.flatness < 0.001
                                      ? Text("< \(0.001, format: .number)")
                                      : Text(analysis.medians.flatness, format: .number.precision(.significantDigits(2))),
                                  explanation: "Sıfıra yakın değerler belirgin tonları, bire yakın değerler daha eşit dağılmış gücü gösterir.")
                        MetricRow(title: "Tepe faktörü",
                                  value: Text(analysis.medians.crestFactor, format: decimal),
                                  explanation: "Bir pencerenin en yüksek mutlak örnek değerinin RMS değerine oranı. Burada pencerelerin ortancası gösterilir.")
                        sourceLine
                        if let versions = fingerprint?.resolvedVersions {
                            Text("Analiz sürümü · özellik \(versions.features) · FFT \(versions.fft) · kalite \(versions.quality)")
                                .font(.footnote)
                                .foregroundStyle(MWTheme.muted)
                        }
                    }
                    .padding(.top, 12)
                } label: {
                    MWDisclosureLabel(title: "Gelişmiş ölçüm bilgileri")
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(MWTheme.surface, in: RoundedRectangle(cornerRadius: 18))
            } else {
                Label("Eski seviye ölçümü", systemImage: "clock.arrow.circlepath")
                    .font(.headline)
                Text("Bu ölçüm yalnızca dijital seviye içerir. Spektral referans ilerlemesine dahil edilmez.")
                    .foregroundStyle(MWTheme.muted)
                Text("Tepe \(LevelSummary.decibels(measurement.peak), format: decimal) dBFS")
                sourceLine
            }
        }
        .navigationTitle("Ölçüm ayrıntısı")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Ölçümü sil", systemImage: "trash", role: .destructive) { confirmingDelete = true }
            }
        }
        .alert("Ölçüm silinsin mi?", isPresented: $confirmingDelete) {
            Button("Sil", role: .destructive) {
                deleteOnDisappear = true
                dismiss()
            }
            Button("Vazgeç", role: .cancel) {}
        } message: {
            if measurement.isReference {
                Text("Bu bir referans. Silersen yerine yeni referans alman gerekir ve önceki karşılaştırmalar görünmeyebilir.")
            } else {
                Text("Bu ölçüm kalıcı olarak silinir.")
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
            Text("Örnekleme hızı · \(measurement.sampleRate, format: .number) Hz")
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
            .accessibilityLabel(Text("\(String(localized: title)) hakkında bilgi"))
        }
        .alert(Text(title), isPresented: $showingInfo) {
            Button("Tamam", role: .cancel) {}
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
            return String(localized: "\(points) puan")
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
                Text("Karşılaştırma yok").font(.title3.bold()).accessibilityAddTraits(.isHeader)
                Text("Bu ölçümden önce aynı kademede ve aynı mikrofonla alınmış üç referans gerekir.")
                    .foregroundStyle(MWTheme.muted)
            }
            .mwCard()
        }
    }

    private func headline(_ comparison: BandComparison) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let top = comparison.largestDifferences.first {
                Text("En belirgin değişim").font(.subheadline)
                Text(top.rangeText)
                    .font(.largeTitle.bold())
                    .foregroundStyle(MWTheme.coral)
                Text(top.differencePoints > 0 ? "Bu aralığın sesteki payı arttı." : "Bu aralığın sesteki payı azaldı.")
                    .font(.title3.weight(.semibold))
                Text("Referans \(top.referenceText) · Şimdi \(top.measuredText)")
                    .font(.subheadline.monospacedDigit())
            } else {
                Text("Belirgin fark yok").font(.largeTitle.bold())
                Text("Frekans dağılımı referansla aynı görünüyor.").font(.title3.weight(.semibold))
            }
            Text("Küçük farklar aynı fanın iki ölçümü arasında da oluşabilir.")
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
            Text("En çok değişen aralıklar").font(.headline).accessibilityAddTraits(.isHeader)
            ForEach(comparison.largestDifferences) { band in
                BandChangeRow(band: band, largest: largest)
            }
            Text("Puan, aralığın toplam sesteki yüzde payının ne kadar değiştiğini gösterir.")
                .font(.footnote)
                .foregroundStyle(MWTheme.muted)
        }
        .mwCard()
    }

    private func chart(_ comparison: BandComparison) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Sesin frekanslara dağılımı").font(.headline).accessibilityAddTraits(.isHeader)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 18) { legend }
                VStack(alignment: .leading, spacing: 6) { legend }
            }
            // The thick measured line is drawn first so the thinner dashed reference stays
            // visible on top where both coincide.
            Chart(comparison.bands) { band in
                LineMark(x: .value("Frekans (Hz)", band.centerHz),
                         y: .value("Enerji payı (%)", band.measured * 100),
                         series: .value("Ölçüm", "Yeni ölçüm"))
                .foregroundStyle(MWTheme.coral)
                .lineStyle(StrokeStyle(lineWidth: 3))
                LineMark(x: .value("Frekans (Hz)", band.centerHz),
                         y: .value("Enerji payı (%)", band.reference * 100),
                         series: .value("Ölçüm", "Referans"))
                .foregroundStyle(MWTheme.ink)
                .lineStyle(StrokeStyle(lineWidth: 2, dash: [5, 4]))
            }
            // Limit the log axis to the analysed band range so no empty decade is drawn.
            .chartXScale(domain: comparison.frequencyRange, type: .log)
            .chartXAxis {
                // Fewer ticks at accessibility sizes so "1.000" is not truncated.
                AxisMarks(values: dynamicTypeSize.isAccessibilitySize
                          ? [100, 1_000] : [100, 300, 1_000, 3_000]) {
                    AxisGridLine()
                    AxisTick()
                    AxisValueLabel()
                }
            }
            .chartXAxisLabel("Frekans (Hz)")
            .chartYAxisLabel("Pay (%)")
            // Grows with Dynamic Type so larger axis labels do not squeeze the plot area.
            .frame(height: min(chartHeight, 320))
            // The automatic audio graph bins the log axis linearly, which misdescribes the
            // chart; describe it per frequency band instead.
            .accessibilityChartDescriptor(BandComparisonChartDescriptor(comparison: comparison))
            .accessibilityLabel("Referans ve yeni ölçümün enerji payları")
        }
        .mwCard()
    }

    @ViewBuilder private var legend: some View {
        legendItem("Yeni ölçüm", color: MWTheme.coral, style: StrokeStyle(lineWidth: 3))
        legendItem("Referans", color: MWTheme.ink, style: StrokeStyle(lineWidth: 2, dash: [5, 4]))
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
        .accessibilityValue(Text("\(increased ? String(localized: "Arttı") : String(localized: "Azaldı")), \(band.differenceText)"))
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
        let xAxis = AXCategoricalDataAxisDescriptor(title: String(localized: "Frekans bandı"),
                                                    categoryOrder: labels)
        let yAxis = AXNumericDataAxisDescriptor(title: String(localized: "Enerji payı (%)"),
                                                range: 0...max(maxShare, 1),
                                                gridlinePositions: []) { "%\($0.formatted(percent))" }
        let reference = AXDataSeriesDescriptor(
            name: String(localized: "Referans"), isContinuous: true,
            dataPoints: zip(labels, comparison.bands).map { AXDataPoint(x: $0, y: $1.reference * 100) })
        let measured = AXDataSeriesDescriptor(
            name: String(localized: "Yeni ölçüm"), isContinuous: true,
            dataPoints: zip(labels, comparison.bands).map { AXDataPoint(x: $0, y: $1.measured * 100) })
        return AXChartDescriptor(title: String(localized: "Referans ve yeni ölçümün enerji payları"),
                                 summary: nil, xAxis: xAxis, yAxis: yAxis, additionalAxes: [],
                                 series: [reference, measured])
    }
}
