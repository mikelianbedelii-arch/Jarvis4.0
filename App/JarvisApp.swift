import SwiftUI

@main
struct JarvisApp: App {
    @State private var engine = JarvisEngine()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(engine)
                .task { await engine.start() }
        }
    }
}
