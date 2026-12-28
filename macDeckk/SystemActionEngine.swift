//
//  SystemActionEngine.swift
//  MacDeck (macOS Host)
//
//  Executes whatever a tile represents: launching an app, opening a
//  website, or firing a system control (media keys, brightness, lock,
//  Mission Control, etc). This is the thing DeckNetworkManager calls
//  into when a TRIGGER_SLOT message arrives from the phone.
//

import AppKit
import ApplicationServices
import IOKit.pwr_mgt

extension TileType {
    nonisolated static func macro(_ name: String) -> (CGKeyCode, CGEventFlags)? {
        let fields = name.split(separator: "|", omittingEmptySubsequences: false)
        let allowed: CGEventFlags = [.maskCommand, .maskControl, .maskAlternate, .maskShift]
        guard fields.count == 3, fields[0] == "MACRO", let code = UInt8(fields[1]),
              let flags = UInt64(fields[2]), flags & ~allowed.rawValue == 0 else { return nil }
        return (CGKeyCode(code), CGEventFlags(rawValue: flags))
    }
}

@MainActor
final class SystemActionEngine {

    static let shared = SystemActionEngine()

    /// True once the user has granted Accessibility access for synthesized input.
    private(set) var hasAccessibilityPermission = false

    /// IOPMAssertion used to implement the "Keep Awake" toggle tile.
    private var keepAwakeAssertionID: IOPMAssertionID?
    var isKeepAwakeActive: Bool { keepAwakeAssertionID != nil }

    weak var browserMonitor: BrowserMonitor?
    private let inputQueue = DispatchQueue(label: "com.macdeck.key-events", qos: .userInitiated)
    private var screenRecordTask: Process?
    private var stoppingRecording = false
    private var switchingSpaces = false
    private var desktopOrigin: NSRunningApplication?
    var isRecording: Bool { screenRecordTask?.isRunning == true }

    private init() {
        refreshAccessibilityPermission(prompt: false)
        NotificationCenter.default.addObserver(self, selector: #selector(clearDesktopOrigin),
            name: NSApplication.didResignActiveNotification, object: nil)
    }

    @objc private func clearDesktopOrigin() { desktopOrigin = nil }

    // MARK: - Permissions

    /// Checks (and optionally prompts for) Accessibility access.
    /// Call with `prompt: true` from a user-initiated "grant access" flow;
    /// call with `prompt: false` on launch / app-foreground to just refresh state.
    @discardableResult
    func refreshAccessibilityPermission(prompt: Bool) -> Bool {
        hasAccessibilityPermission = AXIsProcessTrusted()
        if prompt && !hasAccessibilityPermission {
            PermissionTray.open(.accessibility)
        }
        return hasAccessibilityPermission
    }

    // MARK: - Entry point

    /// Return dispatch errors immediately. Every accepted action reports its result via onFinish.
    @discardableResult
    func execute(_ type: TileType, onFinish: (@MainActor (String?) -> Void)? = nil) -> String? {
        let permission = "Allow MacDeck in System Settings → Privacy & Security → Accessibility."
        switch type {
        case .app(let bundleID, let name):
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
                return "Couldn’t find \(name) on this Mac."
            }
            NSWorkspace.shared.openApplication(at: url, configuration: .init()) { app, error in
                let launched = app != nil && error == nil
                Task { @MainActor in onFinish?(launched ? nil : "Couldn’t open \(name).") }
            }
            return nil
        case .systemControl(.unlockMac):
            return "Use the Unlock key on the locked screen."
        case .systemControl(.keepAwake):
            if !toggleKeepAwake() { return "Couldn’t change Keep Awake." }
        case .systemControl(.screenshot):
            return capture(video: false, onFinish: onFinish)
        case .systemControl(let action) where action == .desktop || action == .missionControl:
            guard !switchingSpaces else { return "Wait for the screen to finish switching." }
            switchingSpaces = true
            Task {
                let error = await missionControl(desktop: action == .desktop)
                switchingSpaces = false
                onFinish?(error)
            }
            return nil
        case .systemControl(.screenRecord):
            if screenRecordTask != nil {
                stopRecording()
                onFinish?(nil)
                return nil
            }
            return capture(video: true, onFinish: onFinish)
        case .systemControl(let action):
            if action != .sleepMac, !requireAccessibility() { return permission }
            if action == .quitFrontmostApp && NSApp.isActive { return "Bring the app you want to quit to the front." }
            if action == .emptyTrash && NSWorkspace.shared.frontmostApplication?.bundleIdentifier != "com.apple.finder" {
                return "Bring Finder to the front to empty the Trash."
            }
            performSystemControl(action)
        case .browserControl(let action):
            guard requireAccessibility() else { return permission }
            guard let browser = browserMonitor?.targetBrowser, !browser.isTerminated else {
                return "Bring a supported browser to the front first."
            }
            performBrowserControl(action, pid: browser.processIdentifier)
        case .website(let urlString, _):
            let address = urlString.contains("://") ? urlString : "https://" + urlString
            guard let url = URL(string: address), ["http", "https"].contains(url.scheme?.lowercased()),
                  url.host?.isEmpty == false, NSWorkspace.shared.open(url) else { return "Couldn’t open that website." }
        case .shortcut(let name) where name.hasPrefix("MACRO|"):
            guard requireAccessibility() else { return permission }
            guard let (code, flags) = TileType.macro(name) else {
                return "Record this key combination again."
            }
            guard let target = AppFrontmostMonitor.shared.targetApp, target.isActive || target.activate() else {
                return "Bring the app you want to control to the front."
            }
            Task {
                for _ in 0..<20 where !target.isActive { try? await Task.sleep(for: .milliseconds(15)) }
                guard target.isActive, !RemoteUnlockManager.shared.isLocked else {
                    onFinish?("Shortcut cancelled because the target app changed.")
                    return
                }
                injectShortcut(key: code, flags: flags, onFinish: onFinish)
            }
            return nil
        case .shortcut(let name):
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            process.arguments = ["run", name]
            process.terminationHandler = { task in
                let success = task.terminationStatus == 0
                Task { @MainActor in onFinish?(success ? nil : "Couldn’t run the shortcut “\(name)”.") }
            }
            do { try process.run() }
            catch { return "Couldn’t start Shortcuts." }
            return nil
        case .obsControl(let action):
            guard OBSControlManager.shared.isConnected else { return "Connect OBS in MacDeck settings." }
            OBSControlManager.shared.execute(action) { success in
                onFinish?(success ? nil : "OBS couldn’t complete “\(action.displayName)”. Check OBS and try again.")
            }
            return nil
        case .discordControl(let action):
            DiscordControlManager.shared.execute(action)
        case .tool(let tool) where tool.kind == .developer:
            guard let action = LocalAction.load(tool) else { return "Configure this local task on this Mac first." }
            return action.run(onFinish: onFinish)
        case .tool(let tool) where tool.kind == .window || tool.kind == .workspace:
            guard requireAccessibility() else { return permission }
            let target = tool.kind == .window ? AppFrontmostMonitor.shared.targetApp : nil
            guard tool.kind != .window || target != nil else { return "Focus an app window first." }
            let layout = WindowLayout(target: target)
            Task {
                do {
                    try await Task.detached(priority: .userInitiated) { try layout.apply(tool) }.value
                    onFinish?(nil)
                } catch { onFinish?(error.localizedDescription) }
            }
            return nil
        case .tool(let tool) where tool.kind == .trackpad:
            return "Open this trackpad from a connected Android device."
        case .tool(let tool) where tool.kind == .switchApp && tool.isValid:
            guard requireAccessibility(), switchApp(previous: tool.option == "previous") else { return permission }
        case .tool(let tool) where tool.kind == .text:
            guard tool.isValid else { return "Check the snippet in the editor." }
            if tool.option == "paste" && !requireAccessibility() { return permission }
            return insertText(tool, onFinish: onFinish)
        case .tool, .multiAction, .pageLink:
            return "This key requires a deck."
        }
        onFinish?(nil)
        return nil
    }

    private func switchApp(previous: Bool) -> Bool {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let command = CGEvent(keyboardEventSource: source, virtualKey: 55, keyDown: true),
              let tab = CGEvent(keyboardEventSource: source, virtualKey: 48, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: 48, keyDown: false),
              let release = CGEvent(keyboardEventSource: source, virtualKey: 55, keyDown: false) else { return false }
        command.flags = .maskCommand
        tab.flags = previous ? [.maskCommand, .maskShift] : .maskCommand
        up.flags = tab.flags
        release.flags = []
        for event in [command, tab, up, release] { event.post(tap: .cghidEventTap) }
        return true
    }

    func pointer(_ input: KeyInput) -> String? {
        let error = "Allow MacDeck in Privacy & Security → Accessibility to use the trackpad."
        guard input.validPointer, !RemoteUnlockManager.shared.isLocked,
              AXIsProcessTrusted(), let point = CGEvent(source: nil)?.location else { return error }
        switch input.kind {
        case "nextApp", "previousApp":
            return switchApp(previous: input.kind == "previousApp") ? nil : error
        case "move":
            let target = CGPoint(x: point.x + CGFloat(input.dx), y: point.y + CGFloat(input.dy))
            // Quartz clips movement to the active displays.
            guard let event = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: target, mouseButton: .left) else { return error }
            event.setIntegerValueField(.mouseEventDeltaX, value: Int64(input.dx))
            event.setIntegerValueField(.mouseEventDeltaY, value: Int64(input.dy))
            event.post(tap: .cghidEventTap)
        case "scroll":
            guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                                      wheel1: Int32(input.dy), wheel2: Int32(input.dx), wheel3: 0) else { return error }
            event.post(tap: .cghidEventTap)
        default:
            let right = input.kind == "rightClick"
            let button: CGMouseButton = right ? .right : .left
            guard let down = CGEvent(mouseEventSource: nil, mouseType: right ? .rightMouseDown : .leftMouseDown,
                                     mouseCursorPosition: point, mouseButton: button),
                  let up = CGEvent(mouseEventSource: nil, mouseType: right ? .rightMouseUp : .leftMouseUp,
                                   mouseCursorPosition: point, mouseButton: button) else { return error }
            for count in 1...(input.kind == "doubleClick" ? 2 : 1) {
                for event in [down, up] {
                    event.setIntegerValueField(.mouseEventClickState, value: Int64(count))
                    event.post(tap: .cghidEventTap)
                }
            }
        }
        return nil
    }

    private var pastePending = false

    private func insertText(_ tool: DeckTool, onFinish: (@MainActor (String?) -> Void)?) -> String? {
        guard !pastePending else { return "Wait for the previous paste to finish." }
        let target = AppFrontmostMonitor.shared.targetApp
        if tool.option == "paste" {
            guard let target, target.isActive || target.activate() else { return "Focus an editable field first." }
        }
        let clipboard = NSPasteboard.general
        clipboard.clearContents()
        guard clipboard.setString(tool.target, forType: .string) else { return "Couldn’t copy that text." }
        guard tool.option == "paste", let target else { onFinish?(nil); return nil }
        let revision = clipboard.changeCount
        pastePending = true
        Task {
            defer { pastePending = false }
            for _ in 0..<20 where !target.isActive { try? await Task.sleep(for: .milliseconds(15)) }
            guard target.isActive, !RemoteUnlockManager.shared.isLocked, revision == clipboard.changeCount else {
                onFinish?("Paste cancelled because the target or clipboard changed.")
                return
            }
            injectShortcut(key: 9, flags: .maskCommand, target: target.processIdentifier)
            await finishKeyPresses()
            try? await Task.sleep(for: .milliseconds(100))
            onFinish?(nil)
        }
        return nil
    }

    /// Scans /Applications and /System/Applications for the tile library picker.
    /// Returns (bundle identifier, display name, icon) tuples.
    nonisolated func discoverInstalledApps() -> [(bundleID: String, name: String, icon: NSImage)] {
        let fm = FileManager.default
        let searchDirs = [URL(fileURLWithPath: "/Applications"), URL(fileURLWithPath: "/System/Applications")]
        var results: [(String, String, NSImage)] = []

        for dir in searchDirs {
            let options: FileManager.DirectoryEnumerationOptions = [.skipsHiddenFiles, .skipsPackageDescendants]
            guard let enumerator = fm.enumerator(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: options) else { continue }
            
            for case let url as URL in enumerator {
                if url.pathExtension == "app" {
                    guard let bundle = Bundle(url: url),
                          let bundleID = bundle.bundleIdentifier else { continue }
                    let name = fm.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
                    let icon = NSImage.deckIcon(at: url)
                    icon.size = NSSize(width: 44, height: 44)
                    results.append((bundleID, name, icon))
                }
            }
        }
        return results.sorted { $0.1.localizedCaseInsensitiveCompare($1.1) == .orderedAscending }
    }

    // MARK: - System controls

    private func missionControl(desktop: Bool) async -> String? {
        guard !RemoteUnlockManager.shared.isLocked else { return "Unlock the Mac first." }
        if desktop, let front = NSWorkspace.shared.frontmostApplication {
            if let prior = desktopOrigin, !prior.isTerminated, front.processIdentifier == getpid() {
                desktopOrigin = nil
                return prior.activate() ? nil : "Couldn’t return to the full-screen app."
            }
            // Reopening our window moves to its Space. Activating Finder alone leaves full-screen apps visible.
            let pid = front.processIdentifier
            let fullScreen = await Task.detached(priority: .userInitiated) { WindowLayout.isFullScreen(pid) }.value
            guard front.isActive, !RemoteUnlockManager.shared.isLocked else { return "The active app changed." }
            if fullScreen {
                guard pid != getpid(), !NSApp.windows.contains(where: { $0.styleMask.contains(.fullScreen) }) else {
                    return "Keep MacDeck in a window to show the desktop from a full-screen app."
                }
                let config = NSWorkspace.OpenConfiguration()
                config.createsNewApplicationInstance = false
                guard let host = try? await NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config),
                      host.processIdentifier == getpid() else { return "Couldn’t reach the MacDeck window." }
                func onDesktop() -> Bool {
                    NSApp.isActive && NSApp.windows.contains { $0.canBecomeMain && $0.isOnActiveSpace && $0.isVisible }
                }
                for _ in 0..<50 where !onDesktop() { try? await Task.sleep(for: .milliseconds(30)) }
                guard onDesktop(), !RemoteUnlockManager.shared.isLocked else { return "Couldn’t reach the desktop." }
                desktopOrigin = front
            }
        }
        let error: String? = await withCheckedContinuation { finish in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            process.arguments = ["-n", "-a", "/System/Applications/Mission Control.app"]
                + (desktop ? ["--args", "1"] : [])
            process.terminationHandler = { task in
                finish.resume(returning: task.terminationStatus == 0 ? nil : "Couldn’t open Mission Control.")
            }
            do { try process.run() }
            catch { finish.resume(returning: "Couldn’t start Mission Control.") }
        }
        if error != nil { desktopOrigin = nil }
        return error
    }

    private func performSystemControl(_ action: SystemControlAction) {
        switch action {
        case .brightnessUp:
            postMediaKey(NX_KEYTYPE_BRIGHTNESS_UP)
        case .brightnessDown:
            postMediaKey(NX_KEYTYPE_BRIGHTNESS_DOWN)
        case .kbBrightnessUp:
            postMediaKey(NX_KEYTYPE_ILLUMINATION_UP)
        case .kbBrightnessDown:
            postMediaKey(NX_KEYTYPE_ILLUMINATION_DOWN)
        case .playPause:
            postMediaKey(NX_KEYTYPE_PLAY)
        case .nextTrack:
            postMediaKey(NX_KEYTYPE_NEXT)
        case .previousTrack:
            postMediaKey(NX_KEYTYPE_PREVIOUS)
        case .mute:
            postMediaKey(NX_KEYTYPE_MUTE)
        case .volumeUp:
            postMediaKey(NX_KEYTYPE_SOUND_UP)
        case .volumeDown:
            postMediaKey(NX_KEYTYPE_SOUND_DOWN)
        case .screenshot, .screenRecord, .keepAwake, .unlockMac, .desktop, .missionControl: break
        case .quitFrontmostApp:
            quitFrontmostApp()
        case .lockScreen:
            lockScreen()
        case .sleepMac:
            sleepMac()
        case .emptyTrash:
            emptyTrash()
        case .dnd:
            toggleDND()
        }
    }

    private func performBrowserControl(_ action: BrowserControlAction, pid: pid_t) {
        switch action {
        case .switchTab1: injectShortcut(key: 18, flags: .maskCommand, target: pid) // '1'
        case .switchTab2: injectShortcut(key: 19, flags: .maskCommand, target: pid) // '2'
        case .switchTab3: injectShortcut(key: 20, flags: .maskCommand, target: pid) // '3'
        case .switchTab4: injectShortcut(key: 21, flags: .maskCommand, target: pid) // '4'
        case .switchTab5: injectShortcut(key: 23, flags: .maskCommand, target: pid) // '5'
        case .back: injectShortcut(key: 33, flags: .maskCommand, target: pid) // '['
        case .forward: injectShortcut(key: 30, flags: .maskCommand, target: pid) // ']'
        case .refresh: injectShortcut(key: 15, flags: .maskCommand, target: pid) // 'R'
        case .newTab: injectShortcut(key: 17, flags: .maskCommand, target: pid) // 'T'
        case .closeTab: injectShortcut(key: 13, flags: .maskCommand, target: pid) // 'W'
        }
        
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            NotificationCenter.default.post(name: NSNotification.Name("triggerBrowserTabRefresh"), object: nil)
        }
    }
    
    private func injectShortcut(key: CGKeyCode, flags: CGEventFlags, target: pid_t? = nil,
                                onFinish: (@MainActor (String?) -> Void)? = nil) {
        inputQueue.async {
            guard let source = CGEventSource(stateID: .hidSystemState),
                  let down = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
                  let up = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else {
                Task { @MainActor in onFinish?("Couldn’t send the keyboard shortcut.") }
                return
            }
            for event in [down, up] {
                event.flags = (123...126).contains(key) ? flags.union([.maskNumericPad, .maskSecondaryFn]) : flags
                if let target { event.postToPid(target) } else { event.post(tap: .cghidEventTap) }
                if event === down { Thread.sleep(forTimeInterval: 0.01) }
            }
            if let onFinish { Task { @MainActor in onFinish(nil) } }
        }
    }

    // A zero-delay step must still wait for the preceding key-up event.
    func finishKeyPresses() async {
        await withCheckedContinuation { continuation in
            inputQueue.async { continuation.resume() }
        }
    }

    // MARK: - Media key injection (requires Accessibility)

    /// Posts a synthetic NX system-defined key event, e.g. NX_KEYTYPE_PLAY.
    /// This is the standard trick apps like Stream Deck / MonitorControl use
    /// since there's no public API for triggering media/brightness keys directly.
    private func postMediaKey(_ key: Int32) {
        inputQueue.async {
            Self.postMediaKeyEvent(key, keyDown: true)
            Thread.sleep(forTimeInterval: 0.05)
            Self.postMediaKeyEvent(key, keyDown: false)
        }
    }

    nonisolated private static func postMediaKeyEvent(_ key: Int32, keyDown: Bool) {
        let flags: NSEvent.ModifierFlags = keyDown ? NSEvent.ModifierFlags(rawValue: 0xa00) : NSEvent.ModifierFlags(rawValue: 0xb00)
        let data1 = Int((key << 16) | (Int32(keyDown ? 0xa : 0xb) << 8))
        guard let event = NSEvent.otherEvent(
            with: .systemDefined,
            location: .zero,
            modifierFlags: flags,
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: 0,
            context: nil,
            subtype: 8,
            data1: data1,
            data2: -1
        ) else { return }
        event.cgEvent?.post(tap: .cgSessionEventTap)
        #if DEBUG
        NSLog("PhoneDeck: injected media key \(key) (down: \(keyDown))")
        #endif
    }

    // MARK: - Accessibility-gated system actions

    private func quitFrontmostApp() {
        injectShortcut(key: 12, flags: .maskCommand) // Cmd+Q
    }

    private func toggleDND() {
        injectShortcut(key: 178, flags: [])
    }

    private func emptyTrash() {
        injectShortcut(key: 51, flags: [.maskCommand, .maskShift, .maskAlternate]) // Cmd+Shift+Opt+Delete
    }

    func stopRecording() {
        guard let task = screenRecordTask, task.isRunning, !stoppingRecording else { return }
        stoppingRecording = true
        task.interrupt()
    }

    private func capture(video: Bool, onFinish: (@MainActor (String?) -> Void)?) -> String? {
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first!
        let timestamp = DateFormatter()
        timestamp.dateFormat = "yyyy-MM-dd_HH.mm.ss.SSS"
        let title = video ? "ScreenRecording" : "Screenshot"
        let file = desktop.appendingPathComponent("\(title)_\(timestamp.string(from: Date()))")
            .appendingPathExtension(video ? "mov" : "png")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = (video ? ["-v"] : []) + [file.path]
        process.terminationHandler = { [weak self] task in
            Task { @MainActor [weak self] in
                if self?.screenRecordTask === task {
                    self?.screenRecordTask = nil
                    self?.stoppingRecording = false
                }
                let saved = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                onFinish?(saved > 0 ? nil : "Capture failed. Check Screen Recording and Desktop permissions.")
            }
        }
        do { try process.run() }
        catch { return "Couldn’t start screen capture." }
        if video { screenRecordTask = process }
        return nil
    }

    private func lockScreen() {
        injectShortcut(key: 12, flags: [.maskCommand, .maskControl]) // Cmd+Ctrl+Q
    }

    private func sleepMac() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        process.arguments = ["sleepnow"]
        try? process.run()
    }

    private func toggleKeepAwake() -> Bool {
        if let assertion = keepAwakeAssertionID {
            guard IOPMAssertionRelease(assertion) == kIOReturnSuccess else { return false }
            keepAwakeAssertionID = nil
        } else {
            var id = IOPMAssertionID(0)
            let result = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString,
                IOPMAssertionLevel(kIOPMAssertionLevelOn), "MacDeck Keep Awake" as CFString, &id)
            guard result == kIOReturnSuccess else { return false }
            keepAwakeAssertionID = id
        }
        return true
    }

    // MARK: - Helpers

    @discardableResult
    private func requireAccessibility() -> Bool {
        if !refreshAccessibilityPermission(prompt: false) {
            NotificationCenter.default.post(name: .phoneDeckNeedsAccessibility, object: nil)
        }
        return hasAccessibilityPermission
    }


}

extension Notification.Name {
    /// Posted when an action needs Accessibility permission but it hasn't been granted.
    /// The UI layer observes this to show the "Open Settings" banner seen in the app.
    static let phoneDeckNeedsAccessibility = Notification.Name("phoneDeckNeedsAccessibility")
}
