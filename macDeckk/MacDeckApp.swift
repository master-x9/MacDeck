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
        network.onGridRowsChanged = { [weak store] in store?.matchPhoneLayout($0) }
        network.autoSwitchPageResolver = { [weak store] in store?.autoSwitchPageID(forFrontmostBundleID: $0) }
        network.openLocalPage = { [weak store] in store?.selectedPageID = $0 }
        let rows = UserDefaults.standard.integer(forKey: "MacDeckGridRows")
        if (2...4).contains(rows) { store.matchPhoneLayout(rows) }
        network.observeIntegrations(in: store)
        let updates = AppUpdates.shared
        network.start()
        menuBarController = MenuBarController(pageStore: store, deckNetworkManager: network)
        updates.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        store.streamDeck.stop()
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
        .defaultSize(width: 1080, height: 760)
        .commands {
            SidebarCommands()
            CommandGroup(after: .appInfo) {
                Menu("Permissions") {
                    Button("Accessibility…") { PermissionTray.open(.accessibility) }
                    Button("Screen & System Audio Recording…") { PermissionTray.open(.screenRecording) }
                }
                Button("Check for Updates…") { AppUpdates.shared.checkNow() }
            }
        }
    }
}
