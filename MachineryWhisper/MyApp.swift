import SwiftData
import SwiftUI

@main struct MachineryWhisperApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
                .tint(MWTheme.ink)
                .preferredColorScheme(.light)
        }
        .modelContainer(for: FanProfile.self)
    }
}
