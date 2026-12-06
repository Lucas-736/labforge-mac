import SwiftUI

@main
struct LabForgeIOSApp: App {
    @State private var viewModel = LabForgeIOSViewModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            IOSRootTabView()
                .environment(viewModel)
                .preferredColorScheme(viewModel.preferredColorScheme)
                .tint(IOSClaudePalette.primary)
        }
        .onChange(of: scenePhase) { _, newPhase in
            viewModel.handleScenePhaseChange(newPhase)
        }
    }
}
