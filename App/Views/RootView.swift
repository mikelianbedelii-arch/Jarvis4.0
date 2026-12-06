import SwiftUI

struct RootView: View {
    @Environment(JarvisEngine.self) private var engine

    var body: some View {
        @Bindable var engine = engine
        TabView(selection: $engine.selectedTab) {
            TalkView()
                .tabItem { Label("Talk", systemImage: "waveform") }
                .tag(AppTab.talk)
            FoldersView()
                .tabItem { Label("Folders", systemImage: "folder") }
                .tag(AppTab.folders)
            HistoryView()
                .tabItem { Label("History", systemImage: "clock.arrow.circlepath") }
                .tag(AppTab.history)
            SettingsView()
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag(AppTab.settings)
        }
        .alert("JARVIS", isPresented: Binding(
            get: { engine.errorMessage != nil },
            set: { if !$0 { engine.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(engine.errorMessage ?? "")
        }
    }
}
