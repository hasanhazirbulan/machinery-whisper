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
                Text("Nasıl çalışır?")
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                section("Ölçüm", [
                    "Her fan ve hız kademesi için bir profil aç. Telefonun konumunu not et.",
                    "Aynı koşullarda \(FanProfile.referenceGoal) referans al. Her ölçüm \(Int(MeasurementCapture.standardDuration)) saniye sürer.",
                    "Sonraki ölçümler, sesin frekans dağılımını referanslarla karşılaştırır ve en çok değişen bantları gösterir."
                ])
                section("Sonuçların sınırı", [
                    "Uygulama arıza teşhisi koymaz ve güvenlik kararı için kullanılmamalıdır. Farklar yalnızca sesin değiştiğini gösterir.",
                    "Telefonun konumu, ortam gürültüsü ve fan hızı sonucu etkiler.",
                    "dBFS dijital sinyal seviyesidir. Kalibre edilmiş ses basıncı ölçümü değildir."
                ])
                section("Gizlilik", [
                    "Mikrofon yalnızca sen ölçüm başlattığında kullanılır. Ses cihazında, bellekte işlenir. Ses kaydı saklanmaz.",
                    "Profiller ve ölçüm özetleri uygulamanın içinde saklanır. Uygulama internete veri göndermez, hesap açmaz, reklam veya izleme içermez.",
                    "iCloud veya bilgisayar yedeklemen açıksa bu veriler cihaz yedeğine dahil olabilir.",
                    "Bir ölçümü veya profili istediğin zaman silebilirsin. Uygulamayı silmek, cihazdaki bütün verilerini kaldırır.",
                    "Mikrofon iznini Ayarlar’dan geri alabilirsin."
                ])
                Text("Sürüm \(version)")
                    .font(.footnote)
                    .foregroundStyle(MWTheme.muted)
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Kapat") { dismiss() }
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
