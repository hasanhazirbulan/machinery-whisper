import SwiftData
import SwiftUI

enum MWTheme {
    static let ink = Color("MWInk")
    static let paper = Color("MWPaper")
    static let coral = Color("MWCoral")
    static let muted = Color("MWMuted")
    static let surface = Color("MWSurface")
}

struct MWPage<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                content
            }
            .frame(maxWidth: 520)
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity)
        }
        .background(MWTheme.paper.ignoresSafeArea())
        .foregroundStyle(MWTheme.ink)
        .toolbarBackground(MWTheme.paper, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        // Keeps the title dark when an ink card scrolls under the bar.
        .toolbarColorScheme(.light, for: .navigationBar)
    }
}

/// Pins primary actions above the home indicator via `safeAreaInset`, so they stay reachable on compact
/// screens and at large Dynamic Type sizes while the page content scrolls behind them.
/// Like system bars, the pinned bar stops growing at `accessibility1` so it cannot cover most of a compact
/// screen; the Large Content Viewer shows its labels at full size on long press.
struct MWBottomBar<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 8) {
            content
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .accessibilityShowsLargeContentViewer()
        .frame(maxWidth: 520)
        .padding(.horizontal, 24)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity)
        .background(MWTheme.paper)
        .foregroundStyle(MWTheme.ink)
    }
}

/// Disclosure heading that stays leading-aligned when it wraps at large text sizes
/// (the system disclosure button centres multi-line labels).
struct MWDisclosureLabel: View {
    let title: LocalizedStringKey

    var body: some View {
        Text(title)
            .font(.headline)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct MWBrand: View {
    var body: some View {
        // Stacks the mark above the name when one line does not fit, instead of breaking the name mid-word.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { mark; name }
            VStack(alignment: .leading, spacing: 8) { mark; name }
        }
    }

    private var mark: some View {
        Image("MWMark")
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: 34, height: 34)
            .padding(8)
            .background(MWTheme.coral, in: RoundedRectangle(cornerRadius: 13))
            .accessibilityHidden(true)
    }

    private var name: some View {
        Text("Machinery Whisper")
            .font(.title2.bold())
            .accessibilityAddTraits(.isHeader)
    }
}

extension View {
    func mwCard() -> some View {
        padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MWTheme.surface, in: RoundedRectangle(cornerRadius: 18))
    }
}

struct MWActionStyle: ButtonStyle {
    var secondary = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity, minHeight: 44)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .foregroundStyle(MWTheme.ink)
            .background(secondary || !isEnabled ? MWTheme.surface : MWTheme.coral, in: Capsule())
            .opacity(configuration.isPressed ? 0.8 : 1)
    }
}

struct DemoNotice: View {
    var body: some View {
        if AudioSource.isDemo {
            Label("Simulator demo · Generated sound", systemImage: "waveform")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(MWTheme.muted)
        }
    }
}

struct ContentView: View {
    @Query(sort: \FanProfile.createdAt, order: .reverse) private var profiles: [FanProfile]
    @State private var addingProfile = false
    @State private var showingAbout = false

    var body: some View {
        NavigationStack {
            MWPage {
                MWBrand()
                DemoNotice()
                Text("Your fans")
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                if profiles.isEmpty { EmptyHome() }
                ForEach(profiles) { profile in
                    NavigationLink {
                        ProfileView(profile: profile)
                    } label: {
                        FanCard(profile: profile)
                    }
                    .buttonStyle(.plain)
                }
                // Prominent only until the first fan exists; afterwards the fan cards lead.
                Button("Add fan", systemImage: "plus") { addingProfile = true }
                    .buttonStyle(MWActionStyle(secondary: !profiles.isEmpty))
                Button("How it works · Privacy") { showingAbout = true }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(MWTheme.muted)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .toolbar(.hidden, for: .navigationBar)
            .sheet(isPresented: $addingProfile) { FanFormView() }
            .sheet(isPresented: $showingAbout) { AboutView() }
        }
        // Microphone permission is requested by `MeasurementCapture.record` when the user starts the
        // first measurement, so the system prompt appears with its purpose on screen.
    }
}

/// First launch: the three steps, so the reference idea is clear before any form is filled in.
private struct EmptyHome: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Does your fan sound different?").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            step("1.circle.fill", "Save the fan and the phone’s position.")
            step("2.circle.fill", "Take three short references.")
            step("3.circle.fill", "Measure after maintenance and see which frequencies changed.")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .foregroundStyle(MWTheme.paper)
        .background(MWTheme.ink, in: RoundedRectangle(cornerRadius: 20))
    }

    private func step(_ symbol: String, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: symbol).foregroundStyle(MWTheme.coral).accessibilityHidden(true)
            Text(text)
        }
    }
}

/// A fan with its latest sound and the next step.
private struct FanCard: View {
    let profile: FanProfile

    var body: some View {
        let latest = profile.history.first
        let fingerprint = latest?.fingerprint
        let count = profile.spectralReferenceCount
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(profile.name).font(.title3.bold())
                    Text("Speed \(profile.speed)").font(.subheadline).foregroundStyle(MWTheme.muted)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.forward").font(.footnote.bold()).foregroundStyle(MWTheme.muted)
                    .accessibilityHidden(true)
            }
            if let fingerprint {
                SpectrumTrace(shares: fingerprint.analysis.medianBandShares).frame(height: 52)
            }
            if count < FanProfile.referenceGoal {
                ReferenceProgress(count: count)
                Text("Next step: take reference \(count + 1)").font(.subheadline)
            } else if let latest, let fingerprint, !latest.isReference,
                      let top = BandComparison(measurement: fingerprint,
                                               references: profile.comparableReferences(to: fingerprint))?.largestDifferences.first {
                Text("Biggest change: \(top.rangeText)").font(.subheadline.weight(.semibold))
            } else {
                ReferenceProgress(count: count)
            }
            if let latest {
                Text("Last measured: \(latest.date, format: .dateTime.day().month().hour().minute())")
                    .font(.footnote)
                    .foregroundStyle(MWTheme.muted)
            }
        }
        .mwCard()
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Creates a profile, or edits `profile` when one is given.
struct FanFormView: View {
    private let profile: FanProfile?
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var speed: String
    @State private var position: String
    @State private var saveFailed = false

    init(profile: FanProfile? = nil) {
        self.profile = profile
        _name = State(initialValue: profile?.name ?? "")
        _speed = State(initialValue: profile?.speed ?? "")
        _position = State(initialValue: profile?.position ?? "")
    }

    /// References belong to the speed they were recorded at, so it is fixed after the first measurement.
    private var speedIsLocked: Bool { profile?.canEditSpeed == false }

    private var fields: [String] {
        [name, speed, position].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    var body: some View {
        NavigationStack {
            MWPage {
                Text(profile == nil ? "Add fan" : "Edit profile")
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                ProfileField(title: "Fan name", text: $name)
                if speedIsLocked {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Speed setting").font(.headline)
                        Text(speed)
                        Text("The speed can’t be changed once a profile has measurements. Create a new profile for another speed.")
                            .font(.footnote)
                            .foregroundStyle(MWTheme.muted)
                    }
                    .accessibilityElement(children: .combine)
                } else {
                    ProfileField(title: "Speed setting", text: $speed)
                }
                ProfileField(title: "Phone position", text: $position, multiline: true)
                Text("Describe the phone’s position, direction, and distance from the fan so you can repeat the measurement.")
                    .foregroundStyle(MWTheme.muted)
                if speedIsLocked {
                    Text("If the phone’s actual position has changed, create a new profile. Old references can’t be compared with a new position.")
                        .foregroundStyle(MWTheme.muted)
                }
                Button("Save profile", action: save)
                    .buttonStyle(MWActionStyle())
                    .disabled(fields.contains(where: \.isEmpty))
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .alert("Couldn’t save the profile", isPresented: $saveFailed) {
                Button("OK", role: .cancel) {}
            }
        }
    }

    private func save() {
        if let profile {
            profile.name = fields[0]
            if !speedIsLocked { profile.speed = fields[1] }
            profile.position = fields[2]
        } else {
            context.insert(FanProfile(name: fields[0], speed: fields[1], position: fields[2]))
        }
        do {
            try context.save()
            dismiss()
        } catch {
            context.rollback()
            saveFailed = true
        }
    }
}

private struct ProfileField: View {
    let title: LocalizedStringKey
    @Binding var text: String
    var multiline = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).accessibilityHidden(true)
            TextField(title, text: $text, axis: multiline ? .vertical : .horizontal)
                .padding(14)
                .background(MWTheme.surface, in: RoundedRectangle(cornerRadius: 12))
        }
    }
}

#Preview {
    ContentView()
        .modelContainer(for: FanProfile.self, inMemory: true)
}
