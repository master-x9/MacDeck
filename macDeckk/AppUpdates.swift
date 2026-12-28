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
    • The charcoal editor is back. Use Show on Phone to switch the phone to the page you’re editing.
    • Record shortcuts with held modifiers. Record any older shortcuts that lost their modifiers again.
    • Desktop toggles Show Desktop. Window keys show the part of the screen they fill.
    • System Stats shows live graphs and how much memory is used and left.
    • Choose Neo (4 × 2) or Classic (5 × 3) and enable Stream Deck device in Android Settings.
    • Pair with Add Network Device in Stream Deck. Tap Elgato or MacDeck to switch between square key layouts.
    • Enable Stream Deck in MacDeck Settings and MCP Deck with HTTP in Stream Deck 8 for sharper supported icons.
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
