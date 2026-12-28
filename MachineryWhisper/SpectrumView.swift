import SwiftUI
import UIKit

struct SpectrumView: View {
    let configuration: SpectrumConfiguration
    let shares: [Double]

    private var ticks: [Double] {
        [configuration.lowerHz, sqrt(configuration.lowerHz * configuration.upperHz), configuration.upperHz]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Frequency bands")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            GeometryReader { geometry in
                let gap: CGFloat = 2
                let width = max(1, (geometry.size.width - gap * CGFloat(configuration.bandCount - 1))
                                / CGFloat(configuration.bandCount))
                ZStack(alignment: .bottomLeading) {
                    Path { path in
                        for fraction in [0.0, 0.5, 1.0] {
                            let y = geometry.size.height * fraction
                            path.move(to: CGPoint(x: 0, y: y))
                            path.addLine(to: CGPoint(x: geometry.size.width, y: y))
                        }
                    }
                    .stroke(Color("MWTrack").opacity(0.30), lineWidth: 1)
                    HStack(alignment: .bottom, spacing: gap) {
                        ForEach(0..<configuration.bandCount, id: \.self) { index in
                            let raw = index < shares.count ? shares[index] : 0
                            let fraction = SpectrumTrace.fraction(raw)
                            RoundedRectangle(cornerRadius: 2)
                                .fill(MWTheme.coral)
                                .frame(width: width, height: geometry.size.height * fraction)
                        }
                    }
                }
            }
            .frame(height: 126)
            .accessibilityHidden(true)

            ViewThatFits(in: .horizontal) {
                HStack {
                    axisLabel(ticks[0])
                    Spacer()
                    axisLabel(ticks[1])
                    Spacer()
                    axisLabel(ticks[2])
                }
                HStack {
                    axisLabel(ticks[0])
                    Spacer()
                    axisLabel(ticks[2])
                }
            }
            .font(.caption)
            .foregroundStyle(MWTheme.muted)
            .accessibilityHidden(true)
        }
        .padding(12)
        .background(MWTheme.surface, in: RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Frequency bands")
        .accessibilityValue(accessibilitySummary)
    }

    private func axisLabel(_ frequency: Double) -> Text {
        if frequency >= 1_000 {
            Text("\(frequency / 1_000, format: .number.precision(.fractionLength(0...1))) kHz")
        } else {
            Text("\(frequency, format: .number.precision(.fractionLength(0))) Hz")
        }
    }

    private var accessibilitySummary: Text {
        let edges = configuration.bandEdges
        guard let strongest = shares.indices.max(by: { shares[$0] < shares[$1] }),
              edges.indices.contains(strongest + 1), shares[strongest] > 0 else {
            return Text("Waiting for the spectrum.")
        }
        return Text("The strongest band is between \(edges[strongest], format: .number.precision(.fractionLength(0))) and \(edges[strongest + 1], format: .number.precision(.fractionLength(0))) Hz.")
    }
}

/// Compact, decorative trace of a stored measurement for lists. Same dB mapping as `SpectrumView`.
struct SpectrumTrace: View {
    let shares: [Double]

    static func fraction(_ share: Double) -> Double {
        max(0, min(1, (10 * log10(max(1e-6, share)) + 60) / 60))
    }

    var body: some View {
        Canvas { context, size in
            guard !shares.isEmpty else { return }
            let step = size.width / CGFloat(shares.count)
            for (index, share) in shares.enumerated() {
                let height = max(2, size.height * Self.fraction(share))
                let bar = CGRect(x: CGFloat(index) * step, y: size.height - height, width: max(1, step - 1), height: height)
                context.fill(Path(roundedRect: bar, cornerRadius: 1), with: .color(Color("MWCoral")))
            }
        }
        .accessibilityHidden(true)
    }
}

/// The measurement dial surrounded by the live spectrum: 32 bands mirrored left and right, low
/// frequencies at the top. The bars are the measured band shares, not a decorative animation.
struct LiveDial: View {
    let progress: Double
    let shares: [Double]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            let size = min(geometry.size.width, geometry.size.height)
            ZStack {
                RadialSpectrum(levels: AnimatableLevels(values: levels))
                    .stroke(Color("MWCoral"), style: StrokeStyle(lineWidth: size * 0.014, lineCap: .round))
                    .animation(reduceMotion ? nil : .linear(duration: 0.08), value: shares)
                    .accessibilityHidden(true)
                MWMeasurementDial(progress: progress)
                    .frame(width: size * 0.70, height: size * 0.70)
            }
            .frame(width: size, height: size)
        }
        .aspectRatio(1, contentMode: .fit)
    }

    private var levels: [Double] {
        (0..<32).map { $0 < shares.count ? SpectrumTrace.fraction(shares[$0]) : 0 }
    }
}

struct AnimatableLevels: VectorArithmetic {
    var values: [Double]

    static let zero = AnimatableLevels(values: [])
    static func + (lhs: Self, rhs: Self) -> Self { combine(lhs, rhs, +) }
    static func - (lhs: Self, rhs: Self) -> Self { combine(lhs, rhs, -) }
    mutating func scale(by factor: Double) { values = values.map { $0 * factor } }
    var magnitudeSquared: Double { values.reduce(0) { $0 + $1 * $1 } }

    private static func combine(_ lhs: Self, _ rhs: Self, _ operation: (Double, Double) -> Double) -> Self {
        Self(values: (0..<max(lhs.values.count, rhs.values.count)).map {
            operation($0 < lhs.values.count ? lhs.values[$0] : 0, $0 < rhs.values.count ? rhs.values[$0] : 0)
        })
    }
}

private struct RadialSpectrum: Shape {
    var levels: AnimatableLevels

    var animatableData: AnimatableLevels {
        get { levels }
        set { levels = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let count = levels.values.count
        guard count > 0 else { return path }
        let half = min(rect.width, rect.height) / 2
        let inner = half * 0.76
        for (index, level) in levels.values.enumerated() {
            let length = half * (0.01 + 0.21 * max(0, min(1, level)))
            let offset = (Double(index) + 0.5) / Double(count) * Double.pi
            for angle in [offset, -offset] {
                let direction = CGPoint(x: sin(angle), y: -cos(angle))
                path.move(to: CGPoint(x: rect.midX + direction.x * inner, y: rect.midY + direction.y * inner))
                path.addLine(to: CGPoint(x: rect.midX + direction.x * (inner + length),
                                         y: rect.midY + direction.y * (inner + length)))
            }
        }
        return path
    }
}

/// Full-screen recording state. Sized from the available height so dial, countdown and level stay
/// visible without scrolling; scrolls only when large text needs more room.
struct RecordingView: View {
    let capture: MeasurementCapture
    let profileName: String
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        GeometryReader { geometry in
            let landscape = geometry.size.width > geometry.size.height && geometry.size.height < 500
            let side = landscape ? min(geometry.size.height * 0.85, geometry.size.width * 0.42)
                                 : min(geometry.size.width - 40, geometry.size.height * (dynamicTypeSize.isAccessibilitySize ? 0.32 : 0.56), 460)
            ScrollView {
                Group {
                    if landscape {
                        HStack(spacing: 32) { dial(side); status }
                    } else {
                        VStack(spacing: 20) { dial(side); status }
                    }
                }
                .padding(.horizontal, 20)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
        }
        .background(MWTheme.paper.ignoresSafeArea())
        .foregroundStyle(MWTheme.ink)
        // Auto-Lock would send the app to the background and end the measurement.
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .onChange(of: capture.restarts) { _, count in
            guard count > 0 else { return }
            AccessibilityNotification.Announcement(String(localized: "The measurement started over.")).post()
        }
    }

    private func dial(_ side: CGFloat) -> some View {
        LiveDial(progress: capture.elapsed / capture.duration, shares: capture.spectrum?.frame.bandShares ?? [])
            .frame(width: max(120, side), height: max(120, side))
    }

    private var status: some View {
        let remaining = Int(ceil(max(0, capture.duration - capture.elapsed)))
        return VStack(spacing: 6) {
            Text(profileName).font(.headline).foregroundStyle(MWTheme.muted)
            Text(remaining == 1 ? "1 second left" : "\(remaining) seconds left")
                .font(.largeTitle.bold().monospacedDigit())
                .accessibilityAddTraits(.updatesFrequently)
            Text(capture.restarts == 0 ? "Keep the phone still."
                 : "The audio was briefly interrupted, so the measurement started over. Keep the phone still.")
                .foregroundStyle(MWTheme.muted)
            DemoNotice()
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 18) { level; frequency }
                VStack(spacing: 3) { level; frequency }
            }
            .font(.subheadline.monospacedDigit())
            .padding(.top, 6)
        }
        .multilineTextAlignment(.center)
    }

    private var level: some View {
        Text("Level \(capture.liveDBFS, format: .number.precision(.fractionLength(0))) dBFS")
    }

    @ViewBuilder private var frequency: some View {
        if let frequency = capture.spectrum?.frame.features.dominantHz {
            Text("Dominant \(frequency, format: .number.precision(.fractionLength(0))) Hz")
        } else {
            Text("Waiting for dominant frequency")
        }
    }
}
