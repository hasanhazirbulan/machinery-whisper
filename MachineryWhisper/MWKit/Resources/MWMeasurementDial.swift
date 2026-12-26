import SwiftUI

/// Elapsed fraction of a measurement, from 0 to 1.
struct MWMeasurementDial: View {
    let progress: Double

    var body: some View {
        let fraction = progress.isFinite ? min(1, max(0, progress)) : 0
        GeometryReader { geometry in
            let size = min(geometry.size.width, geometry.size.height)
            ZStack {
                Circle().fill(Color("MWInk"))
                Circle().stroke(Color("MWTrack"), lineWidth: size * 0.024)
                    .padding(size * 0.07)
                Circle().trim(from: 0, to: CGFloat(fraction))
                    .stroke(Color("MWCoral"), style: StrokeStyle(lineWidth: size * 0.024, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .padding(size * 0.07)
                Image("MWMark").renderingMode(.template).resizable()
                    .scaledToFit().foregroundStyle(Color("MWCoral"))
                    .frame(width: size * 0.64)
            }
            .frame(width: size, height: size)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Measurement progress")
        .accessibilityValue(Text(fraction, format: .percent.precision(.fractionLength(0))))
    }
}
