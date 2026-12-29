import SwiftUI

@main
struct DriveApp: App {
    @State private var app = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(app)
                .tint(Theme.accent)
                .onAppear { app.launch() }
                .onChange(of: scenePhase) { _, phase in app.phase(phase) }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        switch app.stage {
        case .starting: Color.clear
        case .signIn: SignInView()
        case .locked: LockedView()
        case .open(let model): HomeView().environment(model)
        }
    }
}
