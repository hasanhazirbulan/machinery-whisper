import SwiftData
import SwiftUI
import UIKit

extension ModelContext {
    /// Deletes immediately; a failed save restores the object, so it stays visible in its list.
    func deleteAndSave(_ model: some PersistentModel) {
        delete(model)
        do { try save() } catch { rollback() }
    }
}

struct ProfileView: View {
    let profile: FanProfile
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var editing = false
    @State private var confirmingDelete = false
    @State private var deleteOnDisappear = false

    var body: some View {
        // Computed once per render; each value walks the profile's measurements.
        let spectralCount = profile.spectralReferenceCount
        let legacyCount = profile.referenceCount
        MWPage {
            DemoNotice()
            VStack(alignment: .leading, spacing: 8) {
                Text(profile.name)
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("Kademe \(profile.speed)")
                    .foregroundStyle(MWTheme.muted)
                ReferenceProgress(count: spectralCount)
                if legacyCount > 0 {
                    Text("Eski seviye referansları: \(legacyCount)")
                        .font(.footnote)
                        .foregroundStyle(MWTheme.muted)
                }
            }
            MeasurementInstructions(speed: profile.speed)
            VStack(alignment: .leading, spacing: 5) {
                Text("Konum notu").font(.subheadline).foregroundStyle(MWTheme.muted)
                Text(profile.position).font(.body.weight(.medium))
            }
            MeasurementHistory(profile: profile)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            MWBottomBar {
                NavigationLink {
                    MeasurementView(profile: profile)
                } label: {
                    if spectralCount < FanProfile.referenceGoal {
                        Text("Referans al · \(Int(MeasurementCapture.standardDuration)) sn")
                    } else {
                        Text("Ölçümü başlat · \(Int(MeasurementCapture.standardDuration)) sn")
                    }
                }
                .buttonStyle(MWActionStyle())
            }
        }
        .navigationTitle("Profil")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu("Profil işlemleri", systemImage: "ellipsis.circle") {
                    Button("Düzenle", systemImage: "pencil") { editing = true }
                    Button("Profili sil", systemImage: "trash", role: .destructive) { confirmingDelete = true }
                }
            }
        }
        .sheet(isPresented: $editing) { FanFormView(profile: profile) }
        .alert("Profil silinsin mi?", isPresented: $confirmingDelete) {
            Button("Sil", role: .destructive) {
                deleteOnDisappear = true
                dismiss()
            }
            Button("Vazgeç", role: .cancel) {}
        } message: {
            Text("Bu profil ve bütün ölçümleri kalıcı olarak silinir.")
        }
        // Deleted once off screen: a visible view must not read a deleted model.
        .onDisappear {
            if deleteOnDisappear { context.deleteAndSave(profile) }
        }
    }
}

struct MeasurementInstructions: View {
    let speed: String

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Ölçümden önce").font(.title3.bold()).accessibilityAddTraits(.isHeader)
            step(1, "Fanı “\(speed)” kademesinde çalıştır.")
            step(2, "Telefonu aynı konuma, aynı yönde ve aynı uzaklıkta koy.")
            step(3, "Ortam sessizken başla.")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .foregroundStyle(MWTheme.paper)
        .background(MWTheme.ink, in: RoundedRectangle(cornerRadius: 20))
    }

    private func step(_ number: Int, _ title: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(number, format: .number)
                .font(.caption.bold())
                .foregroundStyle(MWTheme.ink)
                .padding(6)
                .background(MWTheme.coral, in: Circle())
                .accessibilityHidden(true)
            Text(title).font(.subheadline)
        }
    }
}

/// Three dots for the reference series, with the state in words.
struct ReferenceProgress: View {
    let count: Int

    var body: some View {
        let goal = FanProfile.referenceGoal
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                ForEach(0..<goal, id: \.self) { index in
                    Circle()
                        .fill(index < count ? MWTheme.coral : .clear)
                        .stroke(MWTheme.ink, lineWidth: 1.5)
                        .frame(width: 11, height: 11)
                }
            }
            .accessibilityHidden(true)
            Text(count >= goal ? "Referans hazır" : "\(count) / \(goal) referans")
                .font(.subheadline.weight(.semibold))
        }
    }
}

private struct MeasurementHistory: View {
    let profile: FanProfile

    var body: some View {
        let measurements = profile.history
        // Decoded once for the whole list; `BandComparison` keeps only the comparable ones per row.
        let references = profile.spectralReferences(isDemo: AudioSource.isDemo)
        VStack(alignment: .leading, spacing: 12) {
            Text("Geçmiş").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if measurements.isEmpty {
                Text("Henüz ölçüm yok.").foregroundStyle(MWTheme.muted)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(measurements) { measurement in
                        NavigationLink {
                            MeasurementDetailView(measurement: measurement, profile: profile)
                        } label: {
                            MeasurementRow(measurement: measurement, references: references)
                        }
                        .buttonStyle(.plain)
                        if measurement.id != measurements.last?.id { Divider().padding(.leading, 16) }
                    }
                }
                .background(MWTheme.surface, in: RoundedRectangle(cornerRadius: 18))
            }
        }
    }
}

/// One history line: what it was, when, and its spectrum trace.
private struct MeasurementRow: View {
    let measurement: LevelMeasurement
    let references: [AcousticFingerprint]
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let fingerprint = measurement.fingerprint
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                title(fingerprint).font(.headline)
                Text(measurement.date, format: .dateTime.day().month().hour().minute())
                    .font(.subheadline)
                    .foregroundStyle(MWTheme.muted)
            }
            Spacer(minLength: 0)
            if let shares = fingerprint?.analysis.medianBandShares, !dynamicTypeSize.isAccessibilitySize {
                SpectrumTrace(shares: shares).frame(width: 72, height: 28)
            }
            Image(systemName: "chevron.forward").font(.footnote.bold()).foregroundStyle(MWTheme.muted)
                .accessibilityHidden(true)
        }
        .padding(16)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func title(_ fingerprint: AcousticFingerprint?) -> Text {
        guard let fingerprint else { return Text("Eski seviye ölçümü") }
        if measurement.isReference { return Text("Referans") }
        guard let top = BandComparison(measurement: fingerprint, references: references)?.largestDifferences.first else {
            return Text("Ölçüm")
        }
        return Text(verbatim: "\(top.rangeText) \(top.differencePoints > 0 ? "↑" : "↓")")
            .accessibilityLabel(Text("En belirgin değişim \(top.rangeText), \(top.differenceText)"))
    }
}

/// Result of a reference measurement: what was saved and what comes next.
private struct ReferenceSavedCard: View {
    let count: Int
    let shares: [Double]

    var body: some View {
        let remaining = max(0, FanProfile.referenceGoal - count)
        VStack(alignment: .leading, spacing: 14) {
            Text(remaining == 0 ? "Referans hazır" : "\(count). referans kaydedildi")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            SpectrumTrace(shares: shares).frame(height: 72)
            Text(remaining == 0
                 ? "Fan temizlendiğinde, bakım gördüğünde veya sesi farklı geldiğinde yeni bir ölçüm al."
                 : "Hiçbir şeyi değiştirmeden \(remaining) referans daha al.")
                .font(.body.weight(.medium))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .foregroundStyle(MWTheme.paper)
        .background(MWTheme.ink, in: RoundedRectangle(cornerRadius: 20))
    }
}

private struct MeasurementView: View {
    let profile: FanProfile
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var capture = MeasurementCapture(source: AudioSource.make())
    @State private var task: Task<Void, Never>?
    @State private var result: LevelMeasurement?
    @State private var message: LocalizedStringResource?
    @State private var permissionDenied = false

    var body: some View {
        Group {
            if capture.isRecording {
                RecordingView(capture: capture, profileName: profile.name)
            } else {
                MWPage { preparationAndResult }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            MWBottomBar {
                if let task {
                    Button("Ölçümü iptal et") { task.cancel() }
                        .buttonStyle(MWActionStyle(secondary: true))
                } else {
                    if permissionDenied, let settings = URL(string: UIApplication.openSettingsURLString) {
                        Button("Ayarları aç") { openURL(settings) }.buttonStyle(MWActionStyle(secondary: true))
                    }
                    Button(action: start) {
                        if permissionDenied {
                            Text("Tekrar dene")
                        } else if profile.spectralReferenceCount < FanProfile.referenceGoal {
                            Text("\(profile.spectralReferenceCount + 1). referansı al · \(Int(capture.duration)) sn")
                        } else if let result, !result.isReference {
                            Text("Tekrar ölç · \(Int(capture.duration)) sn")
                        } else {
                            Text("Ölçümü başlat · \(Int(capture.duration)) sn")
                        }
                    }
                    .buttonStyle(MWActionStyle())
                }
            }
        }
        .navigationTitle("Ölçüm")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { task?.cancel() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background, let task {
                task.cancel()
                message = "Uygulama arka plana geçti. Ölçümü yeniden başlat."
            }
        }
    }

    @ViewBuilder private var preparationAndResult: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(profile.name).font(.title.bold()).accessibilityAddTraits(.isHeader)
            Text("Kademe \(profile.speed)").foregroundStyle(MWTheme.muted)
            if result == nil { ReferenceProgress(count: profile.spectralReferenceCount) }
            DemoNotice()
        }

        if let message {
            Text(message)
                .font(.body.weight(.semibold))
                .accessibilityAddTraits(.updatesFrequently)
        }

        if let result {
            if !result.isReference, let fingerprint = result.fingerprint {
                ReferenceComparisonCard(
                    measurement: fingerprint,
                    references: profile.comparableReferences(to: fingerprint)
                )
            } else {
                ReferenceSavedCard(count: profile.spectralReferenceCount, shares: result.fingerprint?.analysis.medianBandShares ?? [])
            }
            NavigationLink {
                MeasurementDetailView(measurement: result, profile: profile) { self.result = nil }
            } label: {
                Text("Ölçüm ayrıntısını aç")
            }
            .buttonStyle(MWActionStyle(secondary: true))
        } else {
            MeasurementInstructions(speed: profile.speed)
            VStack(alignment: .leading, spacing: 5) {
                Text("Konum notu").font(.subheadline).foregroundStyle(MWTheme.muted)
                Text(profile.position).font(.body.weight(.medium))
            }
        }

        #if DEBUG
        if let diagnostics = capture.diagnostics {
            DiagnosticsPanel(diagnostics: diagnostics)
        }
        #endif
    }

    private func start() {
        guard task == nil else { return }
        message = nil
        result = nil
        permissionDenied = false
        task = Task { @MainActor in
            defer { task = nil }
            do {
                let recorded = try await capture.record(acceptsInput: profile.acceptsSpectralInput)
                try Task.checkCancellation()
                guard scenePhase == .active else { throw CaptureError.interrupted }
                let measurement = try profile.makeSpectralMeasurement(from: recorded)
                context.insert(measurement)
                measurement.profile = profile
                do {
                    try context.save()
                    result = measurement
                    AccessibilityNotification.Announcement(String(localized: "Ölçüm kaydedildi.")).post()
                } catch {
                    context.rollback()
                    message = "Ölçüm kaydedilemedi. Tekrar dene."
                }
            } catch is CancellationError {
                if message == nil { message = "Ölçüm iptal edildi." }
            } catch {
                if let failure = error as? CaptureError { capture.noteRejection(failure) }
                show(error)
            }
            if let message { AccessibilityNotification.Announcement(String(localized: message)).post() }
        }
    }

    private func show(_ error: Error) {
        switch error as? CaptureError {
        case .permission:
            permissionDenied = true
            message = "Mikrofon izni gerekli. Ayarlar’dan izin verip tekrar dene."
        case .microphone: message = "Dahili mikrofon doğrulanamadı. Ses aksesuarlarını çıkarıp tekrar dene."
        case .profileInput: message = "Ses girişi bu profilin kayıtlarıyla eşleşmiyor. Bu giriş için yeni bir profil aç."
        case .inputChanged: message = "Ses girişi değişti. Aynı telefon ve mikrofonla tekrar dene."
        case .interrupted: message = "Ölçüm kesildi. Hazır olduğunda tekrar başlat."
        case .silence: message = "Ses seviyesi çok düşük. Fanı ve telefonun konumunu kontrol edip tekrar dene."
        case .clipping: message = "Ses giriş sınırını aştı. Telefonu uzaklaştır ve yeni konumu bir profile kaydet."
        case .sampleRate: message = "Bu örnekleme hızı desteklenmiyor. Ses aksesuarlarını çıkarıp dahili mikrofonla tekrar dene."
        case .insufficientFrames: message = "Analiz için yeterli ses alınamadı. Fanın aynı kademede çalıştığından emin olup tekrar dene."
        case .missingBuffers: message = "Ölçüm sırasında ses örnekleri eksildi. Uygulamayı açık tutup tekrar dene."
        case .invalidSamples: message = "Ses verisi analiz edilemedi. Mikrofon bağlantısını kontrol edip tekrar dene."
        case .formatChanged: message = "Ses biçimi ölçüm sırasında değişti. Ses aksesuarlarını çıkarıp ölçümü yeniden başlat."
        case .discontinuity: message = "Ses akışında kesinti veya tekrar eden veri algılandı. Diğer ses uygulamalarını kapatıp tekrar dene."
        case .timestampUnavailable: message = "Ses akışının sürekliliği doğrulanamadı. Uygulamayı kapatıp yeniden açarak tekrar dene."
        case .inputFormat: message = "Mikrofonun ses biçimi desteklenmiyor. Ses aksesuarlarını çıkarıp tekrar dene."
        case .incomplete, nil: message = "Ses örnekleri tamamlanamadı. Tekrar dene."
        }
    }
}
