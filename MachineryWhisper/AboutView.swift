import SwiftUI

/// How the app works, what it does not claim, and the full privacy statement. Readable offline.
struct AboutView: View {
    @Environment(\.dismiss) private var dismiss

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "–"
        let build = info?["CFBundleVersion"] as? String ?? "–"
        return "\(short) (\(build))"
    }

    var body: some View {
        NavigationStack {
            MWPage {
                Text("How it works")
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                section("Measurement", [
                    "Create a profile for each fan and speed. Note where you place the phone.",
                    "Take \(FanProfile.referenceGoal) references under the same conditions. Each measurement lasts \(Int(MeasurementCapture.standardDuration)) seconds.",
                    "Later measurements compare the sound’s frequency distribution with your references and show the bands that changed most."
                ])
                section("What the results mean", [
                    "The app does not diagnose faults and must not be used for safety decisions. A difference only shows that the sound changed.",
                    "Phone position, background noise, and fan speed affect the result.",
                    "dBFS is a digital signal level. It is not a calibrated sound pressure measurement."
                ])
                section("Privacy", [
                    "The microphone is used only when you start a measurement. Audio is processed in memory on your device. No recording is kept.",
                    "Profiles and measurement summaries are stored inside the app. The app sends no data to the internet and has no accounts, ads, or tracking.",
                    "If you back up to iCloud or a computer, this data may be included in your device backup.",
                    "You can delete a measurement or profile at any time. Deleting the app removes all its data from the device.",
                    "You can turn off microphone access in Settings."
                ])
                Text("Version \(version)")
                    .font(.footnote)
                    .foregroundStyle(MWTheme.muted)
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
    }

    private func section(_ title: LocalizedStringKey, _ paragraphs: [LocalizedStringKey]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
            ForEach(paragraphs.indices, id: \.self) { index in
                Text(paragraphs[index])
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MWTheme.surface, in: RoundedRectangle(cornerRadius: 18))
    }
}
