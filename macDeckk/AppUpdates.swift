import AppKit
import Sparkle

/// Keep Sparkle's progress, cancellation and error UI. The first prompt explicitly
/// includes restart consent, so a completed download needs no second click.
@MainActor
final class UpdatePrompt: SPUStandardUserDriver {
    private var restartApproved = false

    override func showUpdateFound(with appcastItem: SUAppcastItem, state: SPUUserUpdateState,
                                  reply: @escaping (SPUUserUpdateChoice) -> Void) {
        let alert = NSAlert()
        alert.messageText = "MacDeck \(appcastItem.displayVersionString) is available"
        alert.informativeText = (appcastItem.itemDescription ?? "") + "\n\nMacDeck will download the update and restart."
        alert.addButton(withTitle: "Update & Restart")
        alert.addButton(withTitle: "Later")
        NSApp.activate(ignoringOtherApps: true)
        alert.window.level = .floating
        alert.window.collectionBehavior.insert(.moveToActiveSpace)
        alert.window.makeKeyAndOrderFront(nil)
        restartApproved = alert.runModal() == .alertFirstButtonReturn
        reply(restartApproved ? .install : .dismiss)
    }

    override func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        if restartApproved {
            restartApproved = false
            reply(.install)
        } else {
            super.showReady(toInstallAndRelaunch: reply)
        }
    }
}

@MainActor
final class AppUpdates {
    static let shared = AppUpdates()
    let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main,
                             userDriver: UpdatePrompt(hostBundle: .main, delegate: nil), delegate: nil)
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Unknown"
    static let releaseNotes = """
    • Edit any page without moving the phone. Choose Show on Phone to switch pages.
    • Add the first visible key to put a draft in the phone’s page menu.
    • Tap the dots on Android for pages and settings. Turn off Show key names for icons only.
    • Use Settings for live pages, trusted devices and updates.
    • Drag MacDeck into System Settings from MacDeck → Permissions. The tray closes when access is granted.
    • Open Edit → Tools to add an app mixer, soundboard, text snippet or live reading.
    • Click a key to change its size or assign gestures. Choose Run to try it on your Mac.
    • Install an editable page from Marketplace. Use the menu beside Pages to back up or import your deck.

    Pair in Devices to use dials and the trackpad on Android.
    """
    private let versionKey = "MacDeckLastReleaseNotesVersion"
    private static let notesRevision = version + "-" + (Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "")
    private var startupError: Error?
    var shouldShowReleaseNotes: Bool {
        UserDefaults.standard.string(forKey: versionKey) != Self.notesRevision
    }

    private init() {
        let defaults = UserDefaults.standard
        if defaults.string(forKey: versionKey) == nil,
           defaults.string(forKey: "MacDeckHostUUID") == nil {
            markReleaseNotesSeen()
        }
    }

    func markReleaseNotesSeen() {
        UserDefaults.standard.set(Self.notesRevision, forKey: versionKey)
    }

    func start() {
        do {
            try updater.start()
            startupError = nil
            if updater.automaticallyChecksForUpdates { updater.checkForUpdatesInBackground() }
        } catch {
            startupError = error
            NSLog("Could not start MacDeck updates: %@", error.localizedDescription)
        }
    }

    func checkNow() {
        NSApp.activate(ignoringOtherApps: true)
        if let error = startupError {
            NSAlert(error: error).runModal()
        } else {
            updater.checkForUpdates()
        }
    }
}
