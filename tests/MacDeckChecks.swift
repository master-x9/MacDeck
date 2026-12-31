import CoreAudio
import CryptoKit
import AVFAudio
import AppKit
import Foundation
import Network

private extension AudioMixer {
    func simulatePrompt(_ ready: AsyncStream<Void>.Continuation, until done: DispatchSemaphore) {
        ready.yield()
        ready.finish()
        _ = done.wait(timeout: .now() + 4)
    }
}

@main
struct MacDeckChecks {
    @MainActor
    static func main() async throws {
        let home = URL(fileURLWithPath: ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"]!)
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        precondition(support.resolvingSymlinksInPath().path.hasPrefix(home.resolvingSymlinksInPath().path + "/"))
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.accessory)
        UserDefaults.standard.set(false, forKey: "macdeck.streamDeck")
        for name in ["RunningApps", "BrowserControl", "Discord", "OBS"] {
            UserDefaults.standard.set(false, forKey: "phonedeck.show\(name)Page")
        }
        if CommandLine.arguments.contains("--editor-host") {
            try await checkEditor(home)
            return
        }
        if CommandLine.arguments.contains("--stream-deck") {
            let bridge = StreamDeckBridge(port: UInt16(CommandLine.arguments.last!)!)
            bridge.enabled = true
            let limit = ContinuousClock.now + .seconds(5)
            while bridge.pages.isEmpty && ContinuousClock.now < limit {
                try await Task.sleep(for: .milliseconds(20))
            }
            let first = bridge.pages
            precondition(first.count == 4 && first.last?.tiles.compactMap({ $0 }).count == 2, bridge.status)
            let key = first[0].tiles[0]!
            precondition(key.label == "Camera" && first[0].tiles[1]?.label == "Hotkey")
            let payload = try JSONEncoder().encode(first[0].phonePage(rows: 2, active: { _ in false }))
            precondition(!String(decoding: payload, as: UTF8.self).contains("fixture-action"))
            await bridge.refresh()
            precondition(bridge.pages == first)
            try await bridge.press(key.id)
            await bridge.refresh()
            precondition(bridge.pages.count == 1 && bridge.pages[0].tiles[0]?.id != key.id)
            do { try await bridge.press(key.id); preconditionFailure("Stale key") } catch {}
            do { try await bridge.press(bridge.pages[0].tiles[0]!.id); preconditionFailure("Rejected action") } catch {}
            await bridge.refresh()
            precondition(bridge.pages.isEmpty && bridge.status.contains("MCP Deck is off"))
            await bridge.refresh()
            precondition(bridge.pages.isEmpty && bridge.status.contains("Add keys"))
            await bridge.refresh()
            precondition(bridge.pages.count == 1 && bridge.pages[0].tiles[0]?.label == "Unmute")
            let restored = bridge.pages[0].tiles[0]!.id
            await bridge.refresh()
            precondition(bridge.pages.isEmpty)
            do { try await bridge.press(restored); preconditionFailure("Invalid list left a key live") } catch {}
            bridge.enabled = false
            return
        }
        if CommandLine.arguments.contains("--loopback") {
            // cfprefsd can reuse a previous test host's defaults across temporary homes.
            let key = "MacDeckSharedDockSuffix"
            let saved = UserDefaults.standard.string(forKey: key)
            UserDefaults.standard.removeObject(forKey: key)
            defer { UserDefaults.standard.set(saved, forKey: key) }
            try await serve(in: home)
            return
        }
        if CommandLine.arguments.contains("--home") {
            let server = try HomeServer(address: "http://127.0.0.1:" + CommandLine.arguments.last!, token: "fixture")
            try await server.verify()
            let initial = try await server.state("light.desk")
            precondition(!initial.active)
            try await server.perform(DeckTool(kind: .home, target: "light.desk", option: "toggle"))
            let changed = try await server.state("light.desk")
            precondition(changed.active)
            let states = await server.states(["light.desk", "switch.redirect", "switch.large",
                                              "switch.missing1", "switch.missing2", "switch.missing3"])
            precondition(states.count == 6 && states["light.desk"]?.active == true)
            precondition(states.filter { $0.value.detail == "Unavailable" }.count == 5)
            return
        }
        if CommandLine.arguments.contains("--obs") {
            try await checkOBS(port: Int(CommandLine.arguments.last!)!)
            return
        }

        let trayIcon = PermissionAppIcon(frame: NSRect(x: 0, y: 0, width: 64, height: 64))
        trayIcon.image = NSApp.applicationIconImage
        let dragged = trayIcon.draggingItem()
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        precondition(pasteboard.writeObjects([dragged.item as! NSURL]))
        precondition(pasteboard.string(forType: .fileURL) == Bundle.main.bundleURL.absoluteString)
        precondition(PermissionTray.Pane.accessibility.settingsURL.query == "Privacy_Accessibility")
        precondition(PermissionTray.Pane.screenRecording.settingsURL.query == "Privacy_ScreenCapture")
        if CommandLine.arguments.contains("--tray") {
            var granted: PermissionTray.Pane?
            let panel = PermissionTray.present(.accessibility) { $0 == granted }
            try await Task.sleep(for: .milliseconds(600))
            precondition(panel.isVisible)
            PermissionTray.present(.screenRecording) { $0 == granted }
            granted = .accessibility
            try await Task.sleep(for: .milliseconds(650))
            precondition(panel.isVisible, "An old grant closed the new tray")
            granted = .screenRecording
            try await Task.sleep(for: .milliseconds(650))
            precondition(!panel.isVisible)
            granted = nil
            PermissionTray.present(.accessibility) { $0 == granted }
            await Task.yield()
            granted = .accessibility
            try await Task.sleep(for: .milliseconds(650))
            precondition(!panel.isVisible)
            var checks = 0
            PermissionTray.present(.screenRecording) { _ in checks += 1; return false }
            try await Task.sleep(for: .milliseconds(150))
            panel.close()
            let before = checks
            try await Task.sleep(for: .milliseconds(650))
            precondition(checks == before && !panel.isVisible)
            print("Permission tray grant, switching and manual dismissal checks passed")
        }
        if CommandLine.arguments.contains("--silent-audio") { try await checkSoundboard(in: home) }
        let directory = support.appendingPathComponent("PhoneDeck", isDirectory: true)
        let file = directory.appendingPathComponent("pages.json")
        let starter = PageStore()
        precondition(starter.pages.count == 1 && starter.pages[0].tiles.compactMap { $0 }.count == 9)
        precondition(starter.pages[0].tiles.compactMap { $0 }.allSatisfy { $0.keyColor == nil })
        let browser = BrowserMonitor.createPage(tabs: (1...7).map { ("Opened \($0)", "") }, isNewTab: false)
        precondition(browser.tiles[4]?.label == "Opened 5" && browser.tiles[5]?.label == "Back")
        for tile in browser.tiles.prefix(10) {
            let glyph = NSBitmapImageRep(data: tile!.iconData!)!
            precondition(glyph.colorAt(x: 10, y: 10)!.alphaComponent == 0)
        }
        precondition(!starter.runningAppsMonitor.isEnabled && !starter.browserMonitor.isEnabled)
        precondition(starter.allPages == starter.pages)
        let legacy = """
        [{"name":"Saved","pageNumber":1,"tiles":[{"id":"\(UUID())","slotIndex":8,"tileType":{"type":"systemControl","action":"volumeUp"}},null,null,null,null,null,null,null,null,null]}]
        """
        try Data(legacy.utf8).write(to: file)
        let store = PageStore()
        let main = store.pages[0]
        precondition(main.tiles.count == 20 && main.tiles[0]?.slotIndex == 0 && main.triggerBundleIDs.isEmpty)
        let first = main.tiles[0]!
        precondition(main.key(at: -1, matching: nil) == nil && main.key(at: 20, matching: nil) == nil)
        precondition(main.key(at: 0, matching: UUID()) == nil && main.key(at: 0, matching: first.id) == first)
        store.createFolder(at: 1, name: "Audio")
        store.flushPendingSave()
        let backup = try Data(contentsOf: directory.appendingPathComponent("pages-before-workflows.json"))
        precondition(backup == Data(legacy.utf8))
        let child = store.activePage!
        precondition(child.tiles[0]?.label == "Back" && child.tiles[0]?.tileType == .pageLink(pageID: main.id, name: "Saved"))
        store.renamePage(child.id, to: "Music")
        precondition(store.pages[0].tiles[1]?.label == "Music")
        store.assignTile(DeckTile(slotIndex: 0, tileType: .systemControl(action: .unlockMac)), toSlot: 2)
        store.assignTile(DeckTile(slotIndex: 0, tileType: .pageLink(pageID: child.id, name: "Self")), toSlot: 2)
        precondition(store.activePage?.tiles[2] == nil)
        store.moveTile(from: 0, to: 19)
        precondition(store.activePage?.tiles[0] == nil && store.activePage?.tiles[19]?.slotIndex == 19)
        store.setTriggerBundleIDs(["test.music"], forPage: child.id)
        precondition(store.autoSwitchPageID(forFrontmostBundleID: "test.music") == child.id)
        store.duplicatePage(store.activePage!)
        precondition(store.activePage?.triggerBundleIDs == [] && store.activePage?.tiles[19]?.id != child.tiles[0]?.id)
        store.deletePage(child.id)
        precondition(store.pages[0].tiles[1] == nil && store.pages[1].pageNumber == 2)

        let steps = [DeckStep(action: .systemControl(action: .mute), label: "Mute", delayMs: 0),
                     DeckStep(action: .shortcut(name: "Private action"), label: "Shortcut", delayMs: 5)]
        try await checkSteps(steps)
        try checkTools()
        let local = LocalAction(path: "/usr/bin/true", arguments: "path with spaces\n--flag")
        precondition(local.argv == ["path with spaces", "--flag"])
        let program = DeckTool(kind: .developer, target: try local.store(), option: "run")
        precondition(LocalAction.load(program) == local)
        var mismatch = program
        mismatch.option = "open"
        precondition(LocalAction.load(mismatch) == nil)
        let programData = try JSONEncoder().encode(program)
        precondition(!String(decoding: programData, as: UTF8.self).contains("flag"))
        let job = AsyncStream<Bool>.makeStream()
        let dispatch = SystemActionEngine.shared.execute(.tool(program)) { error in
            job.continuation.yield(error == nil)
            job.continuation.finish()
        }
        precondition(dispatch == nil)
        let completed = await job.stream.first(where: { _ in true })
        precondition(completed == true)
        let monitor = DeckMonitor()
        let metrics = Set(DeckTool.Metric.allCases)
        let readings = await monitor.snapshot(metrics)
        precondition(readings.count == metrics.count && readings["Memory"]?.detail.hasSuffix("GB left") == true)
        try await Task.sleep(for: .milliseconds(45))
        let second = await monitor.snapshot(metrics)
        precondition(second["CPU"]?.samples?.count == 1 && second["Upload"]?.detail.hasSuffix("/s") == true)
        precondition(second["Memory"]?.samples?.count == 2 && second["Clock"]?.samples == nil)
        let gib: UInt64 = 1 << 30
        for _ in 0..<30 { _ = await monitor.memory(used: 10 * gib, total: 16 * gib) }
        let memory = await monitor.memory(used: 12 * gib, total: 16 * gib)
        precondition(memory.detail == "12.0 GB used\n4.0 GB left")
        precondition(memory.samples?.count == 30 && memory.samples?.last == 75)
        let capped = await monitor.memory(used: 20 * gib, total: 16 * gib)
        precondition(capped.samples?.last == 100 && capped.detail.hasSuffix("0.0 GB left"))
        let windowIcons = WindowPosition.allCases.compactMap(\.icon)
        precondition(Set(windowIcons).count == WindowPosition.allCases.count)
        precondition(!WindowLayout.isFullScreen(-1))
        precondition(SFSymbolIconGenerator.generate(symbolName: SystemControlAction.desktop.defaultSystemImageName) != nil)
        var shortcutIcons = Set<Data>()
        for name in ["Undo", "Redo", "Find", "Select all", "Save", "Copy", "Paste", "Bold", "Italic", "Underline"] {
            let preset = DeckPlugin.Key.shortcut(name)!
            let icon = SFSymbolIconGenerator.generate(symbolName: preset.symbol)!
            precondition(shortcutIcons.insert(icon).inserted)
            var key = DeckTile(slotIndex: 2, tileType: preset.action, customLabel: name, iconData: Data([1]))
            store.assignTile(key, toSlot: 2)
            precondition(store.activePage?.tiles[2]?.iconData == icon)
            key.hasCustomIcon = true
            store.assignTile(key, toSlot: 2)
            precondition(store.activePage?.tiles[2]?.iconData == key.iconData)
        }
        let field = MacroRecorderNSView()
        field.isRecording = true
        var combo = ""
        field.onRecord = { code, name, held in
            precondition(name == "F")
            combo = "MACRO|\(code)|\(held.rawValue)"
        }
        let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command, .shift, .capsLock],
            timestamp: 0, windowNumber: 0, context: nil, characters: "F", charactersIgnoringModifiers: "F",
            isARepeat: false, keyCode: 3)!
        precondition(field.performKeyEquivalent(with: event))
        precondition(TileType.macro(combo)?.0 == 3 && TileType.macro(combo)?.1 == [.maskShift, .maskCommand])
        let board = Soundboard()
        try board.press(DeckTool(kind: .sound, target: "all", option: "stop"))
        let missing = DeckTool(kind: .sound, target: "/missing/sound.wav", option: "toggle")
        precondition((try? board.press(missing)) == nil && !board.playing(missing.target))
        let sequence = DeckTile(slotIndex: 2, tileType: .multiAction(steps: steps), customLabel: "Cue", keyColor: "amber")
        store.assignTile(sequence, toSlot: 2)
        store.flushPendingSave()
        let reloaded = PageStore()
        precondition(reloaded.pages == store.pages)
        let page = store.activePage!
        let phone = page.phonePage(rows: 2, active: { $0.id == sequence.id })
        var draft = DeckPage(name: "Draft", pageNumber: 7)
        precondition(!draft.hasKeys(rows: 4))
        draft.tiles[15] = DeckTile(slotIndex: 15, tileType: .systemControl(action: .mute))
        precondition(!draft.hasKeys(rows: 3) && draft.hasKeys(rows: 4))
        for control in SystemControlAction.allCases {
            precondition(NSImage(systemSymbolName: control.keySymbol, accessibilityDescription: nil) != nil, control.keySymbol)
            let glyph = NSBitmapImageRep(data: control.phoneGlyph!)!
            precondition(glyph.pixelsWide == 224 && glyph.pixelsHigh == 224 && glyph.hasAlpha)
        }
        draft.tiles[0] = DeckTile(slotIndex: 0, tileType: .systemControl(action: .mute), hasCustomIcon: true,
                                  iconData: Data([3, 2, 1]))
        let custom = draft.phonePage(rows: 4, active: { _ in false })
        precondition(custom.tiles[15]?.hasCustomIcon == false)
        precondition(custom.tiles[15]?.iconData == SystemControlAction.mute.phoneGlyph)
        precondition(custom.tiles[0]?.hasCustomIcon == true && custom.tiles[0]?.iconData == Data([3, 2, 1]))
        precondition(phone.tiles.count == 10 && phone.tiles[2]?.isActive == true)
        precondition(phone.tiles[2]?.tileType == .shortcut(name: "Cue") && page.tiles[19] != nil)
        let wire = try JSONEncoder().encode(ServerMessage.pageSync([phone]))
        precondition(!String(decoding: wire, as: UTF8.self).contains("Private action"))
        try checkWire(page: page)
        try checkStreamDeckArtwork(in: home)
        try checkArtwork()
        try await checkIndependentDisplays()
        precondition(["10.0.0.2", "172.31.0.1", "192.168.0.9", "169.254.2.3"].allSatisfy(DeckNetworkManager.isLocalAddress))
        precondition(!["8.8.8.8", "127.0.0.1", "172.32.0.1", "localhost"].contains(where: DeckNetworkManager.isLocalAddress))
        let token = "f54b9841-723e-4318-b737-8ec2ce602b1a"
        let hostID = "3A0FFADC-E87A-4688-A458-051981886540"
        let request = Data("MACDECK/2? \(token)".padding(toLength: 192, withPad: " ", startingAt: 0).utf8)
        let answer = DiscoveryResponder.reply(to: request, hostID: hostID, name: "Studio Mac")
        precondition(answer == Data("MACDECK/2! \(token) \(hostID) Studio Mac".utf8))
        for bad in [Data(request.dropLast()), request + Data([0]), Data(repeating: 65, count: 192), answer!] {
            precondition(DiscoveryResponder.reply(to: bad, hostID: hostID, name: "Studio") == nil)
        }
        let longName = String(repeating: "é", count: 90)
        precondition(DiscoveryResponder.reply(to: request, hostID: hostID, name: longName)!.count <= request.count)
        for host in ["10.0.0.2", "::ffff:10.0.0.2"] {
            precondition(DeckNetworkManager.dockAddress(.init(host)) == IPv4Address("10.0.0.2"))
        }
        for host in ["127.0.0.1", "::1", "::ffff:8.8.8.8", "example.org"] {
            precondition(DeckNetworkManager.dockAddress(.init(host)) == nil)
        }

        let network = DeckNetworkManager()
        network.pagesProvider = { store.pages }
        network.selectedPageID = { store.selectedPageID }
        network.openLocalPage = { store.selectedPageID = $0 }
        network.trigger(pageID: page.id, slot: 19, tileID: UUID())
        precondition(store.selectedPageID == page.id)
        network.trigger(pageID: LockedPageProvider.lockedPageID, slot: 0, tileID: nil)
        precondition(network.actionError == nil)
        network.trigger(pageID: page.id, slot: 19, tileID: page.tiles[19]?.id)
        precondition(store.selectedPageID == main.id)
        precondition(network.actionEngine.execute(.systemControl(action: .unlockMac)) != nil)
        precondition(network.actionEngine.execute(.website(url: "file:///tmp", name: "Bad")) != nil)

        let packs = try DeckPlugin.catalog()
        precondition(packs.count >= 6)
        for pack in packs {
            let json = try JSONEncoder().encode(pack)
            let decoded = try DeckPlugin.read(json)
            try await store.installPlugin(decoded)
            precondition(store.activePage?.tiles.compactMap { $0 }.count == pack.keys.count)
            precondition(store.activePage?.tiles.compactMap { $0 }.allSatisfy { $0.iconData != nil && $0.keyColor == nil } == true)
        }
        var untrusted = packs[0]
        untrusted.keys[0].kind = "developer"
        precondition((try? untrusted.page()) == nil)
        store.selectedPageID = main.id
        let source = store.pages.count
        store.createFolder(at: 4, name: "Related")
        let export = try DeckProfile(pages: store.pages).encoded()
        let imported = try DeckProfile.decode(export)
        precondition(imported.count == source + 1 && imported[0].id != store.pages[0].id)
        precondition(imported[0].tiles[4]?.tileType == .pageLink(pageID: imported.last!.id, name: "Related"))
        precondition(imported.last!.tiles[0]?.tileType == .pageLink(pageID: imported[0].id, name: imported[0].name))
        precondition(imported[0].tiles[4]?.id != store.pages[0].tiles[4]?.id)
        store.flushPendingSave()
        let beforeImport = store.pages
        let blocked = directory.appendingPathComponent("MacDeck Before Import.json")
        try FileManager.default.createDirectory(at: blocked, withIntermediateDirectories: false)
        do {
            try await store.addImportedPages(imported)
            preconditionFailure("A failed backup must abort import")
        } catch { precondition(store.pages == beforeImport && PageStore().pages == beforeImport) }
        try FileManager.default.removeItem(at: blocked)
        try await store.addImportedPages(imported)
        store.flushPendingSave()
        let prior = try DeckProfile.read(directory.appendingPathComponent("MacDeck Before Import.json"))
        precondition(prior.count == source + 1 && PageStore().pages.count == 2 * prior.count)
        var invalid = imported
        invalid[0].tiles[4]?.tileType = .systemControl(action: .unlockMac)
        for malformed in [invalid, [imported[0]], imported + imported] {
            let data = try DeckProfile(pages: malformed).encoded()
            precondition((try? DeckProfile.decode(data)) == nil)
        }
        try Data("broken".utf8).write(to: file)
        let recovered = PageStore()
        precondition(recovered.saveError != nil)
        recovered.addPage()
        recovered.flushPendingSave()
        let copies = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        precondition(copies.contains { (try? Data(contentsOf: $0)) == Data("broken".utf8) })
        print("Mac deck storage, navigation, safety and playback checks passed")
    }

    @MainActor
    static func checkIndependentDisplays() async throws {
        var page = DeckPage(name: "Live", pageNumber: 1)
        let clock = DeckTile(slotIndex: 0, tileType: .tool(DeckTool(kind: .widget, target: "Clock", option: "readout")))
        page.tiles[0] = clock
        page.tiles[1] = DeckTile(slotIndex: 1, tileType: .tool(DeckTool(kind: .volume, target: "test.Player", option: "dial")))
        let network = DeckNetworkManager()
        network.pagesProvider = { [page] }
        network.selectedPageID = { page.id }
        let (ready, signal) = AsyncStream<Void>.makeStream()
        let done = DispatchSemaphore(value: 0)
        let prompt = Task { await AudioMixer.shared.simulatePrompt(signal, until: done) }
        for await _ in ready { break }
        network.previewing = .run
        for level in 0...50 {
            network.setLevel(level, pageID: page.id, slot: 1, tileID: page.tiles[1]!.id)
        }
        let limit = ContinuousClock.now + .seconds(2)
        while network.display(clock).detail == "…" && ContinuousClock.now < limit {
            try await Task.sleep(for: .milliseconds(10))
        }
        network.previewing = .hidden
        network.stop()
        done.signal()
        await prompt.value
        _ = await AudioMixer.shared.snapshot([])
        await Task.yield()
        precondition(network.actionError == nil, "A queued fader ran after the host stopped")
        precondition(network.display(clock).detail != "…", "Waiting for audio permission blocked the clock")
    }

    static func checkSteps(_ steps: [DeckStep]) async throws {
        var calls = [TileType]()
        let clock = ContinuousClock()
        let start = clock.now
        await DeckStep.run(steps) { calls.append($0); return true }
        precondition(calls == steps.map(\.action) && start.duration(to: clock.now) >= .milliseconds(5))
        calls.removeAll()
        await DeckStep.run(steps) { calls.append($0); return false }
        precondition(calls == [steps[0].action])
        calls.removeAll()
        for bad in [TileType.systemControl(action: .lockScreen), .systemControl(action: .unlockMac),
                    .systemControl(action: .emptyTrash), .multiAction(steps: steps), .pageLink(pageID: UUID(), name: "Page")] {
            await DeckStep.run([steps[0], DeckStep(action: bad, label: "", delayMs: 0)]) { _ in
                preconditionFailure("Invalid sequences must fail before dispatch")
            }
        }
        var delayed = steps
        delayed[0].delayMs = 60_000
        let task = Task { await DeckStep.run(delayed) { calls.append($0); return true } }
        await Task.yield()
        task.cancel()
        let completed = await task.value
        precondition(!completed)
        precondition(calls.isEmpty)
        delayed[0].delayMs += 1
        precondition(!delayed[0].isValid)
    }

    @MainActor
    static func checkSoundboard(in home: URL) async throws {
        let file = home.appendingPathComponent("silence.caf")
        do {
            let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
            let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48_000)!
            pcm.frameLength = pcm.frameCapacity
            for channel in 0..<2 { pcm.floatChannelData![channel].initialize(repeating: 0, count: 48_000) }
            var settings = format.settings
            settings[AVLinearPCMIsNonInterleaved] = false
            try AVAudioFile(forWriting: file, settings: settings).write(from: pcm)
        }
        let board = Soundboard()
        let sound = DeckTool(kind: .sound, target: file.path, option: "toggle")
        let restart = DeckTool(kind: .sound, target: file.path, option: "restart")
        var changes = 0
        board.onChange = { changes += 1 }
        try board.press(sound)
        try await Task.sleep(for: .milliseconds(160))
        precondition(board.playing(file.path))
        let system = AudioHardwareSystem.shared
        let device = try system.defaultOutputDevice
        let ids = try system.processes.filter { (try? $0.pid) == getpid() }.map(\.id)
        guard let device, AudioMixer.playing(Set(ids), on: device.id) else {
            throw DeckError("The current output could not be matched to the silent test process.")
        }
        precondition(!AudioMixer.playing(Set(ids), on: kAudioObjectUnknown))
        try board.press(sound)
        precondition(!board.playing(file.path))
        try board.press(restart)
        try board.press(restart)
        try board.press(DeckTool(kind: .sound, target: "all", option: "stop"))
        precondition(!board.playing(file.path))
        try board.press(sound)
        let count = changes
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while changes == count && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(40)) }
        precondition(changes > count && !board.playing(file.path))
        print("Mac silent soundboard, restart, stop all, natural completion and Core Audio process matching passed")
    }

    static func checkTools() throws {
        precondition(HomeServer.valid("light.desk", service: "toggle"))
        precondition(!HomeServer.valid("lock.front_door", service: "turn_on"))
        precondition(!HomeServer.valid("scene.foo", service: "toggle"))
        precondition(!HomeServer.valid("switch.x/../../", service: "turn_on"))
        precondition((try? HomeServer(address: "http://example.org", token: "x")) == nil)
        precondition((try? HomeServer(address: "http://192.168.1.2:8123", token: "x")) != nil)
        for (code, track) in [("pShu", false), ("pRep", false), ("pDur", true), ("ID  ", true)] {
            let property = try SpotifyBridge.property(code, track: track)
            precondition(property.descriptorType == typeObjectSpecifier)
        }
        precondition(SpotifyBridge.progress(position: 60, length: 120_000) == 50)
        precondition(SpotifyBridge.progress(position: 90, length: 0) == 0)
        precondition(SpotifyBridge.progress(position: 160, length: 120_000) == 100)
        precondition(SpotifyBridge.coverURL("https://i.scdn.co/image/cover") != nil)
        precondition(SpotifyBridge.coverURL("https://i.scdn.co@example.org/image/test") == nil)
        precondition(SpotifyBridge.coverURL("file:///tmp/cover") == nil)
        let work = CGRect(x: -1800, y: 40, width: 1800, height: 1100)
        let frame = CGRect(x: -1800, y: 40, width: 900, height: 550)
        let saved = SavedWindow(app: "id", name: "Test", display: "a", frame: frame, work: work)
        precondition(saved.frame(in: CGRect(x: 0, y: 0, width: 800, height: 600)) == CGRect(x: 0, y: 0, width: 400, height: 300))
        for position in WindowPosition.allCases {
            precondition(work.contains(position.frame(for: frame, in: work)))
        }
        precondition(DeckTool(kind: .workspace, target: "saved", option: "restore", windows: [saved]).isValid)
        precondition(!DeckTool(kind: .workspace, target: "saved", option: "restore", windows: [saved, saved]).isValid)
        let text = DeckTool(kind: .text, target: "Hello\nPrivate…", option: "paste")
        let volume = DeckTool(kind: .volume, target: "test.Player", option: "dial")
        precondition(text.isValid && !text.acceptsLevel && volume.acceptsLevel && !volume.canSequence)
        precondition(!DeckTool(kind: .text, target: String(repeating: "é", count: 8193), option: "paste").isValid)
        precondition(!DeckTool(kind: .volume, target: "", option: "mute").isValid)
        let second = SwitchSide(label: "Off", steps: [DeckStep(action: .tool(text), label: "Text", delayMs: 0)])
        let toggle = TileType.multiAction(steps: second.steps, alternate: second)
        precondition(toggle.isValid && !TileType.multiAction(steps: second.steps).isValid)
        var page = DeckPage(name: "P0", pageNumber: 1)
        page.tiles[0] = DeckTile(slotIndex: 0, tileType: toggle)
        page.tiles[1] = DeckTile(slotIndex: 1, tileType: .tool(text))
        page.tiles[2] = DeckTile(slotIndex: 2, tileType: .tool(volume))
        let trackpad = DeckTool(kind: .trackpad, target: "pointer", option: "trackpad")
        precondition(trackpad.isValid && !trackpad.canSequence)
        page.tiles[3] = DeckTile(slotIndex: 3, tileType: .tool(trackpad), span: "large", bindings: ["hold": second.steps[0]])
        precondition(page.firstOpenSlot(rows: 2) == 5 && page.cells(rows: 2).count == 7)
        precondition(page.firstOpenSlot(rows: 3) == 5 && page.cells(rows: 3).count == 12)
        page.tiles[4] = DeckTile(slotIndex: 4, tileType: .tool(text), span: "wide")
        precondition(page.cells(rows: 2).map(\.id) == Array(0..<10) && page.cells(rows: 3).count == 15)
        precondition(page.cells(rows: 4).map(\.id) == Array(0..<20))
        page.tiles[4] = nil
        page.tiles[2]?.bindings = ["up": second.steps[0]]
        precondition(!page.tiles[2]!.validOptions)
        page.tiles[2]?.bindings = nil
        precondition(TileType.shortcut(name: "MACRO|5|1048576").validForImport)
        for value in ["MACRO||42|0", "MACRO|999|0", "MACRO|42|1", "MACRO|0|"] {
            precondition(!TileType.shortcut(name: value).validForImport)
        }
        var same = DeckTile(slotIndex: 3, tileType: .tool(trackpad))
        same.retainOptions(from: page.tiles[3])
        precondition(same.bindings?["hold"]?.label == "Text")
        var replacement = DeckTile(slotIndex: 3, tileType: .tool(DeckTool(kind: .widget, target: "CPU", option: "readout")))
        replacement.retainOptions(from: page.tiles[3])
        precondition(replacement.bindings == nil && replacement.span == same.span)
        let pad = page.phonePage(rows: 2, active: { _ in false }).tiles[3]!
        precondition(pad.gestureLabels == ["hold": "Text"] && pad.bindings == nil && pad.control == "trackpad")
        let move = KeyInput(kind: "move", dx: 23, dy: -14)
        precondition(move.validPointer && !KeyInput(kind: "scroll", dx: .min).validPointer)
        precondition(!KeyInput(kind: "click", dx: 1).validPointer && !KeyInput(kind: "type").validPointer)
        let press = ClientCommand.keyInput(pageID: page.id, slotIndex: 3, tileID: pad.id, input: move)
        guard case .keyInput(_, 3, _, let decoded) = try JSONDecoder().decode(ClientCommand.self, from: JSONEncoder().encode(press)) else {
            preconditionFailure("Key input did not round trip")
        }
        precondition(decoded.dx == 23 && decoded.dy == -14)
        let local = try JSONDecoder().decode(DeckPage.self, from: JSONEncoder().encode(page))
        precondition(local == page)
        let wire = try JSONEncoder().encode(page.phonePage(rows: 2, active: { _ in false }))
        for secret in ["Private", "test.Player", "steps", "alternate", "bindings"] {
            precondition(!String(decoding: wire, as: UTF8.self).contains(secret))
        }
        let command = ClientCommand.setLevel(pageID: page.id, slotIndex: 2, tileID: page.tiles[2]!.id, value: 65)
        guard case .setLevel(_, 2, _, 65) = try JSONDecoder().decode(ClientCommand.self, from: JSONEncoder().encode(command)) else {
            preconditionFailure("Level command did not round trip")
        }
        let matches = AudioMixer.matching("test.Player", in: [("test.Player", 1), ("test.Player.helper.Renderer", 2), ("test.Player2", 3), ("test.Player.helperFake", 4)])
        precondition(matches == [1, 2])
        var samples: [Float] = [1, -1, 0.25, 0]
        var result: [Float] = [0, 0, 0, 0]
        samples.withUnsafeMutableBytes { source in
            result.withUnsafeMutableBytes { destination in
                var input = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: 16, mData: source.baseAddress))
                var output = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: 16, mData: destination.baseAddress))
                let gain = MixerGain(25)
                gain.render(&input, &output)
                precondition(!gain.formatChanged.load(ordering: .relaxed))
                precondition(Array(destination.bindMemory(to: Float.self)) == [0.25, -0.25, 0.0625, 0])
                gain.percent.store(0, ordering: .relaxed)
                gain.render(&input, &output)
                precondition(destination.allSatisfy { $0 == 0 })
                gain.percent.store(100, ordering: .relaxed)
                gain.render(&input, &output)
                precondition(Array(destination.bindMemory(to: Float.self)) == [1, -1, 0.25, 0])
                input.mBuffers.mNumberChannels = 1
                gain.render(&input, &output)
                precondition(gain.formatChanged.load(ordering: .relaxed))
            }
        }
        precondition(result == [0, 0, 0, 0])
    }

    static func checkWire(page: DeckPage) throws {
        let decoder = JSONDecoder()
        let old = Data(#"{"command":"HELLO","clientID":"client","deviceName":"Old","protocolVersion":2}"#.utf8)
        guard case .hello(_, _, 2, 2, nil, false, false, nil, false) = try decoder.decode(ClientCommand.self, from: old) else {
            preconditionFailure("Old phones need full icons and do not report page visibility")
        }
        let pause = try JSONEncoder().encode(ClientCommand.pageVisible(nil))
        guard case .pageVisible(nil, nil, nil, nil, nil, nil) = try decoder.decode(ClientCommand.self, from: pause) else {
            preconditionFailure("Background pause lost")
        }
        for online in [true, false] {
            let wire = try JSONEncoder().encode(ClientCommand.pageVisible(nil, dockOnline: online))
            guard case .pageVisible(nil, nil, nil, nil, online, nil) = try decoder.decode(ClientCommand.self, from: wire) else {
                preconditionFailure("Lost device availability")
            }
        }
        let live = Data(#"{"command":"PAGE_VISIBLE","pageID":null,"artwork":199,"slots":5}"#.utf8)
        guard case .pageVisible(nil, 199, 5, nil, nil, nil) = try decoder.decode(ClientCommand.self, from: live) else {
            preconditionFailure("Missing Stream Deck frame revision")
        }
        let samples = Data(repeating: 64, count: 64 * 15)
        precondition(StreamDeckPanel.rows(for: samples, fallback: 4) == 3)
        precondition(StreamDeckPanel.rows(for: samples.prefix(64 * 8), fallback: 4) == 2)
        precondition(StreamDeckPanel.rows(for: samples.dropLast(), fallback: 3) == nil)
        precondition(StreamDeckPanel.rows(for: nil, fallback: 2) == 2)
        precondition(StreamDeckPanel.rows(for: nil, fallback: 4) == nil)
        let measured = try JSONEncoder().encode(ClientCommand.pageVisible(nil, artwork: 201, slots: 7, samples: samples, deckPID: 128))
        guard case .pageVisible(nil, 201, 7, samples, nil, 128) = try decoder.decode(ClientCommand.self, from: measured) else {
            preconditionFailure("Lost key samples")
        }
        let key = page.tiles[2]!
        let command = ClientCommand.triggerSlot(pageID: page.id, slotIndex: 2, tileID: key.id)
        let encoded = try JSONEncoder().encode(command)
        guard case .triggerSlot(page.id, 2, key.id) = try decoder.decode(ClientCommand.self, from: encoded) else {
            preconditionFailure("Key ID lost")
        }
        let change = try JSONEncoder().encode(ServerMessage.switchToPage(pageID: page.id))
        guard case .switchToPage(page.id) = try decoder.decode(ServerMessage.self, from: change) else {
            preconditionFailure("Page switch lost")
        }
    }

    static func checkStreamDeckArtwork(in home: URL) throws {
        precondition(StreamDeckPanel.product(rows: 2, pid: nil) == "154/MN")
        precondition(StreamDeckPanel.product(rows: 2, pid: 154) == "154/MN")
        precondition(StreamDeckPanel.product(rows: 3, pid: 128) == "128/MC")
        precondition(StreamDeckPanel.product(rows: 3, pid: nil) == "185/MC")
        precondition(StreamDeckPanel.product(rows: 2, pid: 128) == nil && StreamDeckPanel.product(rows: 3, pid: 154) == nil)
        let root = home.resolvingSymlinksInPath().appendingPathComponent("ProfilesV3")
        let folder = root.appendingPathComponent("Fixture.sdProfile")
        let layerID = UUID(), action = UUID()
        let layer = folder.appendingPathComponent("Profiles/\(layerID)")
        let images = layer.appendingPathComponent("Images")
        try FileManager.default.createDirectory(at: images, withIntermediateDirectories: true)
        let icon = SystemControlAction.mute.phoneGlyph!
        try icon.write(to: images.appendingPathComponent("key.png"))
        try icon.write(to: root.appendingPathComponent("outside.png"))
        try FileManager.default.createSymbolicLink(at: images.appendingPathComponent("link.png"),
                                                  withDestinationURL: root.appendingPathComponent("outside.png"))
        try JSONSerialization.data(withJSONObject: ["Device": ["UUID": "test"]])
            .write(to: folder.appendingPathComponent("manifest.json"))
        let states = [["Image": "Images/key.png", "Title": "Mute"], ["Image": "Images/link.png"],
                      ["Image": "Images/../../../../outside.png"]]
        let key: [String: Any] = ["ActionID": action.uuidString, "States": states, "Settings": ["Secret": "private"]]
        let controller: [String: Any] = ["Type": "Keypad", "Actions": ["2,1": key]]
        try JSONSerialization.data(withJSONObject: ["Controllers": [controller]])
            .write(to: layer.appendingPathComponent("manifest.json"))
        func read(_ state: Int, device: String = "test", id: UUID = action, rows: Int = 3) -> [StreamDeckArtwork] {
            StreamDeckPanel(device: device, id: layerID, keys: [.init(id: id, column: 2, row: 1, state: state)])
                .artwork(root: root, rows: rows)
        }
        let result = read(0)
        precondition(result.count == 1 && result[0].slot == 7 && result[0].image == icon && result[0].title == "Mute")
        let renamed = StreamDeckPanel(device: "test", id: layerID, keys: [
            .init(id: action, column: 2, row: 1, state: 0, liveTitle: "Updated")
        ])
        precondition(renamed.artwork(root: root, rows: 3).first?.title == "Updated")
        precondition(read(0, rows: 2).first?.slot == 6 && read(0, rows: 4).isEmpty)
        precondition(read(0, id: UUID()).isEmpty && read(0, device: "other").isEmpty)
        precondition((1...3).allSatisfy { read($0).isEmpty })
        let data = try JSONEncoder().encode(ServerMessage.keyArtwork(199, result))
        precondition(!String(decoding: data, as: UTF8.self).contains("private"))
        guard case .keyArtwork(199, let keys) = try JSONDecoder().decode(ServerMessage.self, from: data),
              keys.first?.image == icon else { preconditionFailure("Lost original key artwork") }
        let vectors = root.deletingLastPathComponent().appendingPathComponent("Plugins/com.elgato.spotify.sdPlugin/imgs/volume")
        try FileManager.default.createDirectory(at: vectors, withIntermediateDirectories: true)
        let svg = vectors.appendingPathComponent("down.svg")
        try Data(#"<svg xmlns="http://www.w3.org/2000/svg" width="144" height="144"><circle cx="72" cy="72" r="45"/></svg>"#.utf8).write(to: svg)
        let volume: [String: Any] = ["ActionID": action.uuidString, "UUID": "com.elgato.spotify.volume", "States": [[String: Any]()],
                                     "Settings": ["volumeStep": -10, "Secret": "private"]]
        let controls: [String: Any] = ["Type": "Keypad", "Actions": ["2,1": volume]]
        try JSONSerialization.data(withJSONObject: ["Controllers": [controls]])
            .write(to: layer.appendingPathComponent("manifest.json"))
        let plugin = read(0)
        precondition(plugin.count == 1 && plugin[0].title == "-10" && NSBitmapImageRep(data: plugin[0].image)?.pixelsWide == 448)
        let panel = StreamDeckPanel(device: "test", id: layerID, keys: [.init(id: action, column: 2, row: 1, state: 0)])
        precondition(panel.artwork(root: root, rows: 3, slots: 1).isEmpty)
        try Data(#"<svg width="144" height="144"><image href="file:///example"/></svg>"#.utf8).write(to: svg)
        precondition(read(0).isEmpty)
        func writePlugin(_ type: String, style: [String: Any] = [:], settings: [String: Any] = ["graphStyle": "area"]) throws {
            let key: [String: Any] = ["ActionID": action.uuidString, "UUID": type, "States": [style],
                                      "Settings": settings]
            let control: [String: Any] = ["Type": "Keypad", "Actions": ["2,1": key]]
            try JSONSerialization.data(withJSONObject: ["Controllers": [control]])
                .write(to: layer.appendingPathComponent("manifest.json"))
        }
        try writePlugin("com.elgato.streamdeck.system.openapp", settings: ["bundle_id": "com.apple.TextEdit", "exec": "private"])
        let apps = read(0)
        precondition(apps.count == 1 && apps[0].appIcon == true && apps[0].image.count <= 128 * 1024)
        precondition(NSBitmapImageRep(data: apps[0].image)!.pixelsWide >= 224)
        let wire = String(decoding: try JSONEncoder().encode(ServerMessage.keyArtwork(200, apps)), as: UTF8.self)
        precondition(!wire.contains("private") && !wire.contains("com.apple.TextEdit"))
        try writePlugin("com.elgato.streamdeck.system.openapp", settings: ["bundle_id": "../example.app"])
        precondition(read(0).isEmpty)
        let large = NSImage(size: CGSize(width: 1200, height: 600), flipped: false) { bounds in
            NSColor.red.setFill()
            bounds.fill()
            return true
        }
        let logo = large.pngData(size: large.size)!
        try logo.write(to: images.appendingPathComponent("large.png"))
        try writePlugin("test.logo", style: ["Image": "Images/large.png"])
        let scaled = NSBitmapImageRep(data: read(0)[0].image)!
        precondition(scaled.pixelsWide == 448 && scaled.pixelsHigh == 448)
        precondition(scaled.colorAt(x: 224, y: 0)!.alphaComponent == 0 && scaled.colorAt(x: 224, y: 224)!.alphaComponent == 1)
        let jpeg = NSBitmapImageRep(data: logo)!.representation(using: .jpeg, properties: [:])!
        try jpeg.write(to: images.appendingPathComponent("photo.jpg"))
        try writePlugin("test.photo", style: ["Image": "Images/photo.jpg"])
        precondition(NSBitmapImageRep(data: read(0)[0].image)!.pixelsWide == 448)
        let playback = vectors.deletingLastPathComponent().appendingPathComponent("playback")
        try FileManager.default.createDirectory(at: playback, withIntermediateDirectories: true)
        for (name, radius) in [("play", 40), ("pause", 12)] {
            let glyph = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"144\" height=\"144\"><circle cx=\"72\" cy=\"72\" r=\"\(radius)\"/></svg>"
            try Data(glyph.utf8).write(to: playback.appendingPathComponent(name + ".svg"))
        }
        try writePlugin("com.elgato.spotify.player-control", settings: ["multimediaCommand": "togglePlayPause"])
        let toggle = read(0)
        precondition(toggle.count == 1 && toggle[0].overlay == true && toggle[0].alternate != nil && toggle[0].alternate != toggle[0].image)
        try writePlugin("com.elgato.spotify.player-control", settings: ["multimediaCommand": "togglePlayPause", "showArtwork": true])
        try checkSpotifyKeys(root: root, panel: panel)
        try writePlugin("com.nativehardwaremonitor.cpu", style: ["Title": "CPU", "TitleAlignment": "top"])
        for rows in [2, 3] {
            let n = rows == 2 ? 96 : 72
            let meter = read(0, rows: rows)
            precondition(meter.count == 1 && meter[0].meter == true && meter[0].title == "CPU")
            let sheet = NSBitmapImageRep(data: meter[0].image)!
            precondition(sheet.pixelsWide == 5 * n && sheet.pixelsHigh == 21 * n / 4)
        }
        try writePlugin("com.elgato.streamdeck.page.previous")
        precondition(read(0).count == 1)
        let custom = root.deletingLastPathComponent().appendingPathComponent("Plugins/local.sample.sdPlugin")
        try FileManager.default.createDirectory(at: custom, withIntermediateDirectories: true)
        try icon.write(to: custom.appendingPathComponent("lamp@2x.png"))
        try writePlugin("local.sample.light")
        for image in ["lamp", "../lamp", "link"] {
            let action: [String: Any] = ["UUID": "local.sample.light", "States": [["Image": image]]]
            try JSONSerialization.data(withJSONObject: ["Actions": [action]])
                .write(to: custom.appendingPathComponent("manifest.json"))
            precondition(read(0).first?.image == (image == "lamp" ? icon : nil))
        }
    }

    static func checkSpotifyKeys(root: URL, panel: StreamDeckPanel) throws {
        let data = root.deletingLastPathComponent().appendingPathComponent("Data/com.elgato.spotify")
        let cache = data.appendingPathComponent("spotify-track-cache")
        let collection = data.appendingPathComponent("fixture/spotify-collections/spotify")
        try FileManager.default.createDirectory(at: collection, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: cache.appendingPathComponent("thumbs"), withIntermediateDirectories: true)
        let address = "https://i.scdn.co/image/" + String(repeating: "a", count: 40)
        let entry = ["title": "Fixture", "artist": "Test", "artworkUrl": address]
        try JSONSerialization.data(withJSONObject: ["items": [["title": "Different", "artist": "Test"], entry, entry]])
            .write(to: collection.appendingPathComponent("queue.json"))
        let id = Insecure.MD5.hash(data: Data(address.utf8)).map { String(format: "%02x", $0) }.joined()
        let hash = String(repeating: "b", count: 40)
        let path = cache.appendingPathComponent("thumbs/" + hash + ".jpg")
        try JSONSerialization.data(withJSONObject: [id: ["artworkHash": hash, "accessedAt": 123] as [String: Any]])
            .write(to: cache.appendingPathComponent("images-index.json"))
        let image = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 144, pixelsHigh: 144, bitsPerSample: 8,
            samplesPerPixel: 1, hasAlpha: false, isPlanar: false, colorSpaceName: .deviceWhite, bytesPerRow: 144, bitsPerPixel: 8)!
        memset(image.bitmapData!, 255, 72 * 144)
        memset(image.bitmapData! + 72 * 144, 0, 72 * 144)
        let jpg = image.representation(using: .jpeg, properties: [:])!
        try jpg.write(to: path)
        var samples = Data(repeating: 0, count: 64 * 15)
        precondition(panel.artwork(root: root, rows: 3, samples: samples).first?.background == nil)
        samples.replaceSubrange((7 * 64)..<(7 * 64 + 32), with: Data(repeating: 255, count: 32))
        let keys = panel.artwork(root: root, rows: 3, samples: samples)
        precondition(keys.first?.background == jpg && keys.first?.coverSource?.absoluteString == address)
        for i in 0..<64 {
            let x = i % 8 * 2 - 7, y = i / 8 * 2 - 7
            if x * x + y * y < 44 { samples[7 * 64 + i] = 100 }
        }
        precondition(panel.artwork(root: root, rows: 3, samples: samples).first?.background == jpg)
        let encoded = try JSONEncoder().encode(keys)
        precondition(!String(decoding: encoded, as: UTF8.self).contains("scdn.co"))
        precondition(panel.artwork(root: root, rows: 3, samples: samples.dropLast()).first?.background == nil)
        let plugin = SpotifyKeyArtwork(root: root.deletingLastPathComponent())
        precondition(plugin.queue([UInt8](repeating: 252, count: 64)) == nil)
        precondition(plugin.queue([]) == nil)
        try FileManager.default.removeItem(at: path)
        try FileManager.default.createSymbolicLink(at: path, withDestinationURL: root.appendingPathComponent("outside.png"))
        precondition(panel.artwork(root: root, rows: 3, samples: samples).first?.background == nil)
    }

    static func checkArtwork() throws {
        let icon = Data((0..<16384).map { UInt8(truncatingIfNeeded: $0) })
        var page = DeckPage(name: "Artwork", pageNumber: 1)
        for slot in page.tiles.indices {
            page.tiles[slot] = DeckTile(slotIndex: slot, tileType: .systemControl(action: .mute), hasCustomIcon: true, iconData: icon)
        }
        let before = page.phonePage(rows: 4, active: { _ in false })
        page.tiles[2]?.customLabel = "Muted"
        let after = page.phonePage(rows: 4, active: { _ in false })
        var update = after.reusingArtwork(from: before)
        let encoder = JSONEncoder()
        let full = try encoder.encode(ServerMessage.pageSync([after]))
        let delta = try encoder.encode(ServerMessage.pageSync([update]))
        precondition(delta.count < full.count / 100)
        var many = (0..<24).map { i in
            DeckPage(name: "Page \(i)", pageNumber: i + 1, tiles: before.tiles)
        }
        let previous = many
        many[8].tiles[0]?.detail = "57%"
        let initial = try encoder.encode(ServerMessage.pageSync(many))
        let patch = ServerMessage.pageUpdate(many, previous: previous, reuseIcons: true, partial: true)
        let bytes = try encoder.encode(patch)
        guard case .pageSync(let changed, true) = patch else { preconditionFailure("Expected a page patch") }
        precondition(changed.count == 1 && changed[0].id == many[8].id && changed[0].tiles[0]?.detail == "57%")
        precondition(bytes.count < initial.count / 1000)
        print("24 pages × 20 keys, one meter updated. Full \(initial.count) bytes, changed page \(bytes.count) bytes")
        many.swapAt(0, 1)
        guard case .pageSync(let all, false) = ServerMessage.pageUpdate(many, previous: previous, reuseIcons: true, partial: true) else {
            preconditionFailure("A reordered deck needs a layout sync")
        }
        precondition(all.count == 24)
        for slot in update.tiles.indices {
            precondition(update.tiles[slot]?.reuseIcon == true && update.tiles[slot]?.iconData == nil)
            update.tiles[slot]?.iconData = before.tiles[slot]?.iconData
            update.tiles[slot]?.reuseIcon = nil
        }
        precondition(update == after)
        page.tiles[0]?.id = UUID()
        page.tiles[0]?.iconData = nil
        page.tiles[1]?.id = UUID()
        page.tiles[1]?.tileType = .systemControl(action: .playPause)
        let refreshed = page.retainingKeyIDs(from: before)
        precondition(refreshed.tiles[0]?.id == before.tiles[0]?.id && refreshed.tiles[1]?.id != before.tiles[1]?.id)
        precondition(refreshed.reusingArtwork(from: before).tiles[0]?.reuseIcon == nil)
        print("20 × 16 KiB icons, one label changed. Full \(full.count) bytes, reused \(delta.count) bytes")
    }

    @MainActor
    static func checkOBS(port: Int) async throws {
        UserDefaults.standard.set("127.0.0.1", forKey: "macdeck.obs.host")
        UserDefaults.standard.set(port, forKey: "macdeck.obs.port")
        let obs = OBSControlManager.shared
        obs.connect()
        let limit = ContinuousClock.now.advanced(by: .seconds(16))
        while !obs.isConnected && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(10)) }
        precondition(obs.isConnected)
        let network = DeckNetworkManager()
        var page = DeckPage(name: "OBS", pageNumber: 1)
        network.pagesProvider = { [page] }
        let start = DeckStep(action: .obsControl(action: .startRecording), label: "Start", delayMs: 5)
        let stop = DeckStep(action: .obsControl(action: .stopRecording), label: "Stop", delayMs: 5)
        let toggle = DeckTile(slotIndex: 0, tileType: .multiAction(steps: [start], alternate: SwitchSide(label: "Stop", steps: [stop])), customLabel: "Start")
        page.tiles[0] = toggle
        for expected in ["Stop", "Start"] {
            network.trigger(pageID: page.id, slot: 0, tileID: toggle.id)
            while network.display(toggle).detail != nil && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(10)) }
            precondition(network.display(toggle).label == expected)
            precondition(network.isActive(toggle) == (expected == "Stop"))
        }
        for scene in ["Intro", "Rejected", "Cancelled", "Timed out", "Disconnected"] {
            let steps = [
                DeckStep(action: .obsControl(action: .switchScene(name: scene)), label: scene, delayMs: 0),
                DeckStep(action: .obsControl(action: .startRecording), label: "Start", delayMs: 0)
            ]
            let key = DeckTile(slotIndex: 0, tileType: .multiAction(steps: steps,
                alternate: scene == "Intro" ? nil : SwitchSide(label: "Unexpected", steps: [stop])))
            page.tiles[0] = key
            network.trigger(pageID: page.id, slot: 0, tileID: key.id)
            precondition(network.isActive(key))
            if scene == "Cancelled" {
                try await Task.sleep(for: .milliseconds(100))
                network.trigger(pageID: page.id, slot: 0, tileID: key.id)
            }
            while network.display(key).detail != nil && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(10)) }
            precondition(!network.isActive(key))
            if scene == "Cancelled" { try await Task.sleep(for: .milliseconds(350)) }
            precondition((network.actionError == nil) == (scene == "Intro" || scene == "Cancelled"))
        }
        precondition(!obs.isConnected)
    }

    @MainActor
    static func checkEditor(_ home: URL) async throws {
        precondition(FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath().path == home.resolvingSymlinksInPath().path)
        let store = PageStore()
        let child = DeckPage(name: "Child", pageNumber: 2)
        let link = DeckTile(slotIndex: 0, tileType: .pageLink(pageID: child.id, name: child.name), keyColor: "teal", span: "large")
        let text = DeckTile(slotIndex: 1, tileType: .tool(DeckTool(kind: .text, target: "private text", option: "copy")), customLabel: "Copy")
        var page = DeckPage(name: "Work", pageNumber: 1)
        page.tiles[0] = link
        page.tiles[1] = text
        page.tiles[2] = DeckTile(slotIndex: 2, tileType: .shortcut(name: "MACRO|3|1048576"))
        page.tiles[3] = DeckTile(slotIndex: 3, tileType: .systemControl(action: .unlockMac))
        store.pages = [page, child]
        let bridge = store.streamDeck
        let editor = bridge.editor!
        let network = DeckNetworkManager()
        network.pagesProvider = { store.allPages }
        network.openLocalPage = { store.selectedPageID = $0 }
        network.observeIntegrations(in: store)
        let path = home.appendingPathComponent("Library/Caches/com.jk.MacDeck/editor/keys.sock")
        editor.start()
        defer { bridge.stop(); store.flushPendingSave() }
        func wait(_ condition: () -> Bool) async throws {
            let limit = ContinuousClock.now + .seconds(6)
            while !condition() && ContinuousClock.now < limit { try await Task.sleep(for: .milliseconds(15)) }
            precondition(condition(), editor.status)
        }
        try await wait { bridge.pages.count == 3 }
        let first = bridge.pages[0]
        precondition(first.name == "Stream Deck" && first.tiles[7]?.id == link.id && first.tiles[7]?.span == nil)
        precondition(first.tiles[7]?.keyColor == nil && store.pages[0].tiles[0]?.keyColor == "teal")
        precondition(first.tiles[7]?.slotIndex == 7 && !bridge.isMCPPage(first.id))
        precondition(bridge.pages[1].tiles[0]?.id == text.id && bridge.pages[2].tiles[0]?.id == text.id)
        precondition(bridge.pages.allSatisfy { $0.pageNumber < 0 && $0.hasKeys(rows: 2) })
        store.gridRows = 3
        precondition(bridge.pages[0] == first)
        store.matchPhoneLayout(3)
        precondition(bridge.pages.count == 2 && bridge.pages[0].id == first.id && bridge.pages[0].tiles[10]?.id == text.id)
        network.trigger(pageID: first.id, slot: 7, tileID: link.id)
        precondition(store.selectedPageID == child.id)
        let manager = RemoteUnlockManager.shared
        _ = manager.perform(NSSelectorFromString("handleScreenLocked:"), with: NSNotification(name: .init("lock"), object: nil))
        try await wait { bridge.pages.isEmpty }
        _ = manager.perform(NSSelectorFromString("handleScreenUnlocked:"), with: NSNotification(name: .init("unlock"), object: nil))
        try await wait { bridge.pages.count == 2 }
        let restored = bridge.pages[0].id
        store.pages[0].tiles[0] = DeckTile(slotIndex: 0, tileType: .systemControl(action: .mute))
        precondition(bridge.pages[0].id == restored && bridge.pages[0].tiles[7] == nil)
        try await wait { bridge.pages.isEmpty && bridge.editorStatus.contains("connected") }
        try "ok".write(to: home.appendingPathComponent("removed"), atomically: true, encoding: .utf8)
        try await wait { bridge.editorStatus.contains("Waiting") }
        bridge.stop()
        precondition(!FileManager.default.fileExists(atPath: path.path))
        try "keep".write(to: path, atomically: true, encoding: .utf8)
        editor.start()
        let kept = try String(contentsOf: path, encoding: .utf8)
        precondition(kept == "keep" && editor.status.contains("Can’t open"))
    }

    @MainActor
    static func serve(in home: URL) async throws {
        let network = DeckNetworkManager()
        let store = PageStore()
        store.pages = [DeckPage(name: "Main", pageNumber: 1)]
        store.selectedPageID = store.pages[0].id
        store.createFolder(at: 0, name: "Studio")
        store.selectedPageID = store.pages[0].id
        let pad = DeckTool(kind: .trackpad, target: "pointer", option: "trackpad")
        let missing = DeckTool(kind: .sound, target: home.appendingPathComponent("private.wav").path, option: "toggle")
        store.assignTile(DeckTile(slotIndex: 2, tileType: .tool(pad), span: "large",
                                  bindings: ["hold": DeckStep(action: .tool(missing), label: "Chime", delayMs: 0)]), toSlot: 2)
        let delay = DeckStep(action: .tool(missing), label: "Chime", delayMs: 10_000)
        let sequence = TileType.multiAction(steps: [delay, delay])
        store.assignTile(DeckTile(slotIndex: 1, tileType: sequence), toSlot: 1)
        network.pagesProvider = { store.pages }
        network.selectedPageID = { store.selectedPageID }
        network.openLocalPage = { store.selectedPageID = $0 }
        network.observeIntegrations(in: store)
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.maximumMessageSize = 4096
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        let listener = try NWListener(using: params)
        listener.newConnectionHandler = { connection in
            Task { @MainActor in network.handleNewConnection(connection) }
        }
        listener.start(queue: .main)
        defer { listener.cancel(); network.stop(); store.flushPendingSave() }
        let timeout = ContinuousClock.now.advanced(by: .seconds(60))
        while (listener.port?.rawValue ?? 0) == 0 && ContinuousClock.now < timeout { try await Task.sleep(for: .milliseconds(20)) }
        try String(listener.port!.rawValue).write(to: home.appendingPathComponent("port"), atomically: true, encoding: .utf8)
        let rename = home.appendingPathComponent("rename")
        let addClock = home.appendingPathComponent("add-clock")
        while ContinuousClock.now < timeout && !FileManager.default.fileExists(atPath: home.appendingPathComponent("stop").path) {
            if let client = network.nearbyPhones.first(where: { $0.name == home.lastPathComponent }),
               network.pairingPhoneID == nil {
                network.selectPhone(client.id)
                if let code = network.pairingCode {
                    try code.write(to: home.appendingPathComponent("code"), atomically: true, encoding: .utf8)
                }
            }
            if let digits = network.comparisonDigits, let id = network.pairingPhoneID {
                let file = home.appendingPathComponent("digits")
                if !FileManager.default.fileExists(atPath: file.path) {
                    try digits.write(to: file, atomically: true, encoding: .utf8)
                }
                if FileManager.default.fileExists(atPath: home.appendingPathComponent("confirm").path) {
                    network.confirmPairing(id, digits: digits)
                }
            }
            let resize = home.appendingPathComponent("resize")
            if FileManager.default.fileExists(atPath: resize.path) {
                try FileManager.default.removeItem(at: resize)
                network.setGridRows(4)
            }
            let edit = home.appendingPathComponent("edit-pages")
            if FileManager.default.fileExists(atPath: edit.path) {
                try FileManager.default.removeItem(at: edit)
                store.selectedPageID = store.pages[1].id
                store.addPage()
                precondition(!network.canShowOnPhone(store.activePage!))
                store.assignTile(DeckTile(slotIndex: 19, tileType: .systemControl(action: .mute)), toSlot: 19)
                precondition(!network.canShowOnPhone(store.activePage!))
                network.syncToPhone()
            }
            let show = home.appendingPathComponent("show-page")
            let firstKey = home.appendingPathComponent("first-key")
            if FileManager.default.fileExists(atPath: firstKey.path) {
                try FileManager.default.removeItem(at: firstKey)
                store.moveTile(from: 19, to: 0)
                precondition(network.canShowOnPhone(store.activePage!))
            }
            let lastKey = home.appendingPathComponent("last-key")
            if FileManager.default.fileExists(atPath: lastKey.path) {
                try FileManager.default.removeItem(at: lastKey)
                store.removeTile(atSlot: 0)
                precondition(!network.canShowOnPhone(store.activePage!))
            }
            let empty = home.appendingPathComponent("empty-deck")
            if FileManager.default.fileExists(atPath: empty.path) {
                try FileManager.default.removeItem(at: empty)
                store.pages = [DeckPage(name: "Empty", pageNumber: 1)]
                store.selectedPageID = store.pages.first?.id
            }
            if FileManager.default.fileExists(atPath: show.path) {
                try FileManager.default.removeItem(at: show)
                store.selectedPageID = store.pages[1].id
                network.syncToPhone()
            }
            if FileManager.default.fileExists(atPath: rename.path) {
                try FileManager.default.removeItem(at: rename)
                store.renamePage(store.pages[1].id, to: "Audio")
            }
            // Deliver the notification directly to this isolated host. Never post a system notification.
            for (flag, method) in [("lock", "handleScreenLocked:"), ("unlock", "handleScreenUnlocked:")] {
                let marker = home.appendingPathComponent(flag)
                if FileManager.default.fileExists(atPath: marker.path) {
                    try FileManager.default.removeItem(at: marker)
                    let manager = RemoteUnlockManager.shared
                    let selector = NSSelectorFromString(method)
                    precondition(manager.responds(to: selector))
                    _ = manager.perform(selector, with: NSNotification(name: .init(flag), object: nil))
                }
            }
            if FileManager.default.fileExists(atPath: addClock.path) {
                try FileManager.default.removeItem(at: addClock)
                let clock = DeckTool(kind: .widget, target: "Clock", option: "readout")
                store.pages[1].tiles[1] = DeckTile(slotIndex: 1, tileType: .tool(clock))
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
