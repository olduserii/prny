import SwiftUI

@main
public struct EcoPrintApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var printerManager = PrinterManager()
    @State private var composerViewModel = PrintComposerViewModel()
    @State private var selectedTab: AppTab = .printer

    public init() {}

    public var body: some Scene {
        WindowGroup {
            MainTabView(
                printerManager: printerManager,
                composerViewModel: composerViewModel,
                selectedTab: $selectedTab
            )
            .task {
                await printerManager.autoDetectWiFiDirectIfAvailable()
            }
            .onChange(of: scenePhase) { _, newPhase in
                if newPhase == .active {
                    Task {
                        await printerManager.autoDetectWiFiDirectIfAvailable()
                    }
                }
            }
            .onOpenURL { incomingURL in
                Task {
                    await composerViewModel.importFile(url: incomingURL)
                    if composerViewModel.hasContent {
                        selectedTab = .compose
                    }
                }
            }
        }
    }
}
