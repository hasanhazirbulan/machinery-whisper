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
                Text("Speed \(profile.speed)")
                    .foregroundStyle(MWTheme.muted)
                ReferenceProgress(count: spectralCount)
                if legacyCount > 0 {
                    Text("Older level references: \(legacyCount)")
                        .font(.footnote)
                        .foregroundStyle(MWTheme.muted)
                }
            }
            MeasurementInstructions(speed: profile.speed)
            VStack(alignment: .leading, spacing: 5) {
                Text("Phone position").font(.subheadline).foregroundStyle(MWTheme.muted)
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
                        Text("Take reference · \(Int(MeasurementCapture.standardDuration)) s")
                    } else {
                        Text("Start measurement · \(Int(MeasurementCapture.standardDuration)) s")
                    }
                }
                .buttonStyle(MWActionStyle())
            }
        }
        .navigationTitle("Profile")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu("Profile actions", systemImage: "ellipsis.circle") {
                    Button("Edit", systemImage: "pencil") { editing = true }
                    Button("Delete profile", systemImage: "trash", role: .destructive) { confirmingDelete = true }
                }
            }
        }
        .sheet(isPresented: $editing) { FanFormView(profile: profile) }
        .alert("Delete this profile?", isPresented: $confirmingDelete) {
            Button("Delete", role: .destructive) {
                deleteOnDisappear = true
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This profile and all its measurements will be permanently deleted.")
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
            Text("Before you measure").font(.title3.bold()).accessibilityAddTraits(.isHeader)
            step(1, "Run the fan at speed “\(speed)”.")
            step(2, "Place the phone in the same position, direction, and distance.")
            step(3, "Start when the surroundings are quiet.")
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
            Text(count >= goal ? "References ready" : "\(count) of \(goal) references")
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
            Text("History").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            if measurements.isEmpty {
                Text("No measurements yet.").foregroundStyle(MWTheme.muted)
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
        guard let fingerprint else { return Text("Older level measurement") }
        if measurement.isReference { return Text("Reference") }
        guard let top = BandComparison(measurement: fingerprint, references: references)?.largestDifferences.first else {
            return Text("Measurement")
        }
        return Text(verbatim: "\(top.rangeText) \(top.differencePoints > 0 ? "↑" : "↓")")
            .accessibilityLabel(Text("Biggest change \(top.rangeText), \(top.differenceText)"))
    }
}

/// Shown for valid but quiet recordings, where the surroundings can weigh as much as the fan.
struct QuietNotice: View {
    static let thresholdDBFS = -60.0
    let rms: Double

    var body: some View {
        if LevelSummary.decibels(rms) < Self.thresholdDBFS {
            Label("This was a quiet recording, so background noise may affect it. For clearer results, create a profile with the phone closer to the fan.",
                  systemImage: "speaker.wave.1")
                .font(.subheadline)
                .mwCard()
        }
    }
}

/// Result of a reference measurement: what was saved and what comes next.
private struct ReferenceSavedCard: View {
    let count: Int
    let shares: [Double]

    var body: some View {
        let remaining = max(0, FanProfile.referenceGoal - count)
        VStack(alignment: .leading, spacing: 14) {
            Text(remaining == 0 ? "References ready" : "Reference \(count) saved")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            SpectrumTrace(shares: shares).frame(height: 72)
            Text(remaining == 0
                 ? "Measure again after the fan is cleaned or serviced, or when it sounds different."
                 : "Keep everything the same and take \(remaining) more.")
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
                    Button("Cancel measurement") { task.cancel() }
                        .buttonStyle(MWActionStyle(secondary: true))
                } else {
                    if permissionDenied, let settings = URL(string: UIApplication.openSettingsURLString) {
                        Button("Open Settings") { openURL(settings) }.buttonStyle(MWActionStyle(secondary: true))
                    }
                    Button(action: start) {
                        if permissionDenied {
                            Text("Try again")
                        } else if profile.spectralReferenceCount < FanProfile.referenceGoal {
                            Text("Take reference \(profile.spectralReferenceCount + 1) · \(Int(capture.duration)) s")
                        } else if let result, !result.isReference {
                            Text("Measure again · \(Int(capture.duration)) s")
                        } else {
                            Text("Start measurement · \(Int(capture.duration)) s")
                        }
                    }
                    .buttonStyle(MWActionStyle())
                }
            }
        }
        .navigationTitle("Measurement")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { task?.cancel() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background, let task {
                task.cancel()
                message = "The app went to the background. Start the measurement again."
            }
        }
    }

    @ViewBuilder private var preparationAndResult: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(profile.name).font(.title.bold()).accessibilityAddTraits(.isHeader)
            Text("Speed \(profile.speed)").foregroundStyle(MWTheme.muted)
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
            QuietNotice(rms: result.rms)
            NavigationLink {
                MeasurementDetailView(measurement: result, profile: profile) { self.result = nil }
            } label: {
                Text("View measurement details")
            }
            .buttonStyle(MWActionStyle(secondary: true))
        } else {
            MeasurementInstructions(speed: profile.speed)
            VStack(alignment: .leading, spacing: 5) {
                Text("Phone position").font(.subheadline).foregroundStyle(MWTheme.muted)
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
                    AccessibilityNotification.Announcement(String(localized: "Measurement saved.")).post()
                } catch {
                    context.rollback()
                    message = "Couldn’t save the measurement. Try again."
                }
            } catch is CancellationError {
                if message == nil { message = "Measurement cancelled." }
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
            message = "Microphone access is required. Allow it in Settings and try again."
        case .microphoneBusy: message = "The microphone is in use by a call or another app. End it and try again."
        case .microphone: message = "Couldn’t verify the built-in microphone. Disconnect audio accessories and try again."
        case .profileInput: message = "This profile was measured with a different phone or microphone. Create a new profile for this one."
        case .inputChanged: message = "The audio input changed. Try again with the same phone and microphone."
        case .interrupted: message = "The measurement was interrupted. Start again when you’re ready."
        case .silence: message = "The sound is too quiet. Check the fan and the phone’s position, then try again."
        case .clipping: message = "The sound exceeded the input limit. Move the phone farther away and save the new position in a profile."
        case .sampleRate: message = "This sample rate isn’t supported. Disconnect audio accessories and try again with the built-in microphone."
        case .insufficientFrames: message = "There wasn’t enough sound to analyze. Make sure the fan is running at the same speed and try again."
        case .missingBuffers: message = "Some audio samples were lost during the measurement. Keep the app open and try again."
        case .invalidSamples: message = "The audio couldn’t be analyzed. Check the microphone and try again."
        case .formatChanged: message = "The audio format changed during the measurement. Disconnect audio accessories and start again."
        case .discontinuity: message = "A gap or repeated data was detected in the audio. Close other audio apps and try again."
        case .timestampUnavailable: message = "Couldn’t verify that the audio was continuous. Close and reopen the app, then try again."
        case .inputFormat: message = "The microphone’s audio format isn’t supported. Disconnect audio accessories and try again."
        case .incomplete, nil: message = "The audio was incomplete. Try again."
        }
    }
}
