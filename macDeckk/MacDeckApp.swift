import SwiftUI
import AppKit

@MainActor
final class MacDeckDelegate: NSObject, NSApplicationDelegate {
    let store = PageStore()
    let network = DeckNetworkManager()
    private var menuBarController: MenuBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        network.pagesProvider = { [weak store] in store?.allPages ?? [] }
        network.selectedPageID = { [weak store] in store?.selectedPageID }
        network.onGridRowsChanged = { [weak store] in store?.gridRows = $0 }
        network.autoSwitchPageResolver = { [weak store] in store?.autoSwitchPageID(forFrontmostBundleID: $0) }
        network.onAutoSwitchPage = { [weak store] in store?.selectedPageID = $0 }
        network.observeIntegrations(in: store)
        let updates = AppUpdates.shared
        network.start()
        menuBarController = MenuBarController(pageStore: store, deckNetworkManager: network)
        updates.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.flushPendingSave()
        SystemActionEngine.shared.stopRecording()
        if SystemActionEngine.shared.isKeepAwakeActive {
            SystemActionEngine.shared.execute(.systemControl(action: .keepAwake))
        }
        network.stop()
    }
}

@main
struct MacDeckApp: App {
    @NSApplicationDelegateAdaptor(MacDeckDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup("MacDeck") {
            ContentView()
                .environmentObject(delegate.store)
                .environmentObject(delegate.network)
        }
        .defaultSize(width: 900, height: 650)
        .commands {
            SidebarCommands()
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { AppUpdates.shared.checkNow() }
            }
        }
    }
}
