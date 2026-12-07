import SwiftUI

@main
public struct EcoPrintApp: App {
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
