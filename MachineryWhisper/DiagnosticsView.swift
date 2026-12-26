#if DEBUG
import SwiftUI
import UIKit

/// Developer-only measurement diagnostics. Compiled into DEBUG builds only.
/// Shows formats, counters and versions; never audio or personal data.
struct DiagnosticsPanel: View {
    let diagnostics: MeasurementDiagnostics

    @State private var copied = false

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 12) {
                Text(diagnostics.summary)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button {
                    UIPasteboard.general.string = diagnostics.summary
                    copied = true
                    AccessibilityNotification.Announcement(String(localized: "Tanılama özeti kopyalandı.")).post()
                } label: {
                    Label(copied ? "Kopyalandı" : "Özeti kopyala", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .buttonStyle(MWActionStyle(secondary: true))
            }
            .padding(.top, 12)
        } label: {
            MWDisclosureLabel(title: "Geliştirici tanılaması")
        }
        .padding(16)
        .background(MWTheme.surface, in: RoundedRectangle(cornerRadius: 18))
        .onChange(of: diagnostics) { copied = false }
    }
}
#endif
