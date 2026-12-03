//
//  DeckNetworkManager.swift
//  MacDeck (macOS Host)
//
//  Advertises MacDeck over Bonjour as `_macdeck._tcp`, runs a
//  WebSocket server on port 62233 via Network.framework, and bridges
//  incoming phone commands to SystemActionEngine.
//
//  NOTE: requires the "Incoming Connections (Server)" App Sandbox
//  entitlement, plus NSLocalNetworkUsageDescription and
//  NSBonjourServices (_macdeck._tcp) in Info.plist, or Bonjour
//  advertising will silently fail / the permission prompt won't appear.
//

import Network
import Combine
import Foundation
import SystemConfiguration

struct TrustedDevice: Codable, Identifiable, Hashable {
    var id: String { clientID }
    let clientID: String
    let deviceName: String
    let lastConnected: Date
    var secret: Data?
}

@MainActor
final class TrustedDeviceStore: ObservableObject {
    static let shared = TrustedDeviceStore()

    @Published private(set) var devices: [TrustedDevice] = []

    private let storeURL: URL

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let bundleID = Bundle.main.bundleIdentifier ?? "com.jk.MacDeck"
        let directoryURL = appSupport.appendingPathComponent(bundleID)

        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        storeURL = directoryURL.appendingPathComponent("TrustedDevices.json")

        load()
    }

    func secret(for clientID: String) -> Data? {
        devices.first { $0.clientID == clientID }?.secret
    }

    func trust(clientID: String, deviceName: String, secret: Data) {
        devices.removeAll { $0.clientID == clientID }
        devices.append(TrustedDevice(clientID: clientID, deviceName: deviceName,
                                     lastConnected: Date(), secret: secret))
        save()
    }

    func forget(clientID: String) {
        devices.removeAll { $0.clientID == clientID }
        save()
    }

    private func load() {
        guard let data = try? Data(contentsOf: storeURL),
              let loaded = try? JSONDecoder().decode([TrustedDevice].self, from: data) else {
            devices = []
            return
        }
        devices = loaded.filter { $0.secret?.count == 16 }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(devices) else { return }
        do {
            try data.write(to: storeURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: storeURL.path)
        } catch {
            NSLog("MacDeck: could not save trusted devices: %@", error.localizedDescription)
        }
    }
}

@MainActor
final class DeckNetworkManager: ObservableObject {

    nonisolated(unsafe) var debugLogging: Bool = false

    nonisolated private func debugLog(_ message: @autoclosure () -> String) {
        guard debugLogging else { return }
        #if DEBUG
        NSLog("MacDeck[NET]: \(message())")
        #endif
    }

    // MARK: - Machine Identity

    private nonisolated static let macIDKey = "MacDeckHostUUID"

    /// Persistent unique identifier for this Mac instance so clients can bind to it.
    nonisolated static var hostID: String {
        if let saved = UserDefaults.standard.string(forKey: macIDKey) {
            return saved
        }
        let newID = UUID().uuidString
        UserDefaults.standard.set(newID, forKey: macIDKey)
        return newID
    }

    /// User-friendly localized Mac computer name for unique Bonjour advertising.
    nonisolated static var computerName: String {
        if let name = SCDynamicStoreCopyComputerName(nil, nil) as String?,
           !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return name
        }
        if let name = Host.current().localizedName,
           !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return name
        }
        return "MacDeck"
    }

    enum ConnectionStatus: Equatable {
        case disconnected
        case waiting
        case connected(deviceName: String)
    }

    @Published private(set) var status: ConnectionStatus = .disconnected

    /// Supplies the full list of pages setup by the user.
    var pagesProvider: (() -> [DeckPage])?
    
    /// Triggered when the client specifies its grid size.
    var onGridRowsChanged: ((Int) -> Void)?

    /// Resolves the page (if any) that should be auto-shown because a given
    /// app just became frontmost on the Mac — wired to
    /// `PageStore.autoSwitchPageID(forFrontmostBundleID:)` by MacDeckApp.
    var autoSwitchPageResolver: ((String?) -> UUID?)?

    /// Lets the Mac-side UI mirror an automatic page switch (so the sidebar
    /// selection follows what the phone just jumped to).
    var onAutoSwitchPage: ((UUID) -> Void)?

    /// Where TRIGGER_SLOT commands get routed. Defaults to the shared engine.
    var actionEngine: SystemActionEngine = .shared

    let requiredProtocolVersion = 2

    struct NearbyPhone: Identifiable, Equatable {
        let id: UUID
        let name: String
        let address: String
        let trusted: Bool
    }

    private final class Peer {
        let connection: NWConnection
        let id = UUID()
        var clientID: String?
        var name = ""
        var rows = 2
        var nonce: Data?
        var session: SecureDeckSession?
        var secret: Data?

        init(_ connection: NWConnection) { self.connection = connection }
    }

    private struct PairingChallenge: Encodable {
        var type = "secureChallenge"
        let nonce: Data
        let needsCode: Bool
    }

    @Published private(set) var nearbyPhones: [NearbyPhone] = []
    @Published private(set) var pairingCode: String?
    @Published private(set) var pairingPhoneID: UUID?

    private let serviceType = "_macdeck._tcp"
    private let port: NWEndpoint.Port = 62233
    private let queue = DispatchQueue(label: "com.macdeck.network")
    private let preferredPhoneKey = "MacDeckPreferredPhone"
    private var listener: NWListener?
    private var peers: [UUID: Peer] = [:]
    private var activePeer: Peer?
    private var lastAutoSwitchedPageID: UUID?
    private var preferredPhone: String? {
        get { UserDefaults.standard.string(forKey: preferredPhoneKey) }
        set { UserDefaults.standard.set(newValue, forKey: preferredPhoneKey) }
    }

    private var restartWorkItem: DispatchWorkItem?
    private var lockStateCancellable: AnyCancellable?
    private var integrationSubscriptions = Set<AnyCancellable>()
    func observeIntegrations(in store: PageStore) {
        let updates = Publishers.MergeMany([
            store.runningAppsMonitor.$runningAppsPage.map { _ in () }.eraseToAnyPublisher(),
            store.$showRunningAppsPage.map { _ in () }.eraseToAnyPublisher(),
            store.$showBrowserControlPage.map { _ in () }.eraseToAnyPublisher(),
            store.obsMonitor.$obsPage.map { _ in () }.eraseToAnyPublisher(),
            store.discordMonitor.$discordPage.map { _ in () }.eraseToAnyPublisher(),
            store.$showDiscordPage.map { _ in () }.eraseToAnyPublisher(),
            store.$showOBSPage.map { _ in () }.eraseToAnyPublisher()
        ])
        updates.sink { [weak self] in self?.broadcastPageUpdate() }.store(in: &integrationSubscriptions)
        store.browserMonitor.$browserPage.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self, weak store] page in
                guard let self, store?.showBrowserControlPage == true else { return }
                self.sendAllPages()
                if let page, !RemoteUnlockManager.shared.isLocked {
                    self.send(.switchToPage(pageID: page.id))
                }
            }.store(in: &integrationSubscriptions)
        var hadCall = false
        DiscordCalls.shared.$page.receive(on: DispatchQueue.main).sink { [weak self, weak store] page in
            let hasCall = page != nil && DiscordCalls.shared.status == .active
            let appeared = !hadCall && hasCall
            hadCall = hasCall
            guard let self, let store, store.showDiscordPage else { return }
            self.sendAllPages()
            if appeared, !RemoteUnlockManager.shared.isLocked {
                if case .connected = self.status { self.send(.switchToPage(pageID: DiscordCalls.pageID)) }
                store.selectedPageID = DiscordCalls.pageID
            }
        }.store(in: &integrationSubscriptions)
    }

    private var frontmostAppCancellable: AnyCancellable?

    // MARK: - Lifecycle

    func start() {
        if lockStateCancellable == nil {
            // Push lock-state changes to the phone as they happen, and switch
            // it to/from the locked-page layout. Owned here (not in the UI
            // layer) so it keeps working even if no window is focused.
            lockStateCancellable = RemoteUnlockManager.shared.$isLocked
                .removeDuplicates()
                .sink { [weak self] isLocked in
                    Task { @MainActor [weak self] in
                        self?.handleLockStateChange(isLocked)
                    }
                }
        }

        if frontmostAppCancellable == nil {
            // Auto-switch the phone's page when a "trigger" app (a
            // per-app custom page, or OBS/Discord) becomes frontmost.
            frontmostAppCancellable = AppFrontmostMonitor.shared.$frontmostBundleID
                .removeDuplicates()
                .sink { [weak self] bundleID in
                    Task { @MainActor [weak self] in
                        self?.handleFrontmostAppChange(bundleID)
                    }
                }
        }

        guard listener == nil else { return }

        let params = NWParameters.tcp
        params.includePeerToPeer = true
        params.acceptLocalOnly = false
        if let tcp = params.defaultProtocolStack.transportProtocol as? NWProtocolTCP.Options {
            tcp.enableKeepalive = true
            tcp.keepaliveIdle = 15
            tcp.keepaliveInterval = 5
            tcp.keepaliveCount = 3
        }

        let wsOptions = NWProtocolWebSocket.Options()
        wsOptions.autoReplyPing = true
        wsOptions.maximumMessageSize = 4096 // Phone commands are small.
        wsOptions.setClientRequestHandler(queue) { _, headers in
            let browser = headers.contains { $0.name.caseInsensitiveCompare("Origin") == .orderedSame }
            return NWProtocolWebSocket.Response(status: browser ? .reject : .accept, subprotocol: nil)
        }
        params.defaultProtocolStack.applicationProtocols.insert(wsOptions, at: 0)

        do {
            let listener = try NWListener(using: params, on: port)

            var txtRecord = NWTXTRecord()
            txtRecord["name"] = Self.computerName
            txtRecord["hostId"] = Self.hostID
            txtRecord["version"] = String(requiredProtocolVersion)
            txtRecord["model"] = "Mac"

            // Register service with the Mac's localized computer name and rich TXT record
            // so multiple Macs on the same LAN advertise distinct, identifiable Bonjour records.
            listener.service = NWListener.Service(name: Self.computerName, type: serviceType, txtRecord: txtRecord)

            listener.stateUpdateHandler = { [weak self, weak listener] state in
                Task { @MainActor in
                    guard let self, let listener, self.listener === listener else { return }
                    self.handleListenerState(state)
                }
            }
            listener.newConnectionHandler = { [weak self, weak listener] connection in
                Task { @MainActor in
                    guard let self, let listener, self.listener === listener else { connection.cancel(); return }
                    self.handleNewConnection(connection)
                }
            }
            listener.serviceRegistrationUpdateHandler = { change in
                switch change {
                case .add(let endpoint):
                    NSLog("MacDeck: Bonjour service registered at \(endpoint) [\(Self.computerName)]")
                case .remove(let endpoint):
                    NSLog("MacDeck: Bonjour service unregistered at \(endpoint)")
                @unknown default:
                    break
                }
            }

            debugLog("Starting listener on port \(port) service type \(serviceType) [\(Self.computerName)]")
            listener.start(queue: queue)
            self.listener = listener
            status = .waiting
        } catch {
            NSLog("MacDeck: failed to start listener: \(error)")
            status = .disconnected
            scheduleRestart()
        }
    }

    func disconnectDevice() {
        guard let activePeer else { return }
        preferredPhone = nil
        close(activePeer)
    }

    func forgetDevice(_ clientID: String) {
        if preferredPhone == clientID { preferredPhone = nil }
        TrustedDeviceStore.shared.forget(clientID: clientID)
        for peer in Array(peers.values) where peer.clientID == clientID { close(peer) }
        refreshPhones()
    }

    func stop() {
        restartWorkItem?.cancel()
        listener?.cancel()
        listener = nil
        for peer in Array(peers.values) { close(peer) }
        status = .disconnected
    }

    private func scheduleRestart(after seconds: TimeInterval = 3) {
        restartWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.start() }
        restartWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func handleListenerState(_ state: NWListener.State) {
        switch state {
        case .failed(let error):
            NSLog("MacDeck: listener failed: \(error)")
            stop()
            scheduleRestart()
        default:
            break
        }
    }

    private func handleNewConnection(_ connection: NWConnection) {
        guard peers.count < 32 else { connection.cancel(); return }
        let peer = Peer(connection)
        peers[peer.id] = peer
        connection.stateUpdateHandler = { [weak self, weak peer] state in
            Task { @MainActor in
                guard let self, let peer, self.peers[peer.id] != nil else { return }
                switch state {
                case .ready: self.receive(on: peer)
                case .failed, .cancelled: self.close(peer)
                default: break
                }
            }
        }
        connection.start(queue: queue)
        Task { @MainActor [weak self, weak peer] in
            try? await Task.sleep(for: .seconds(5))
            if let peer, peer.clientID == nil { self?.close(peer) }
        }
    }

    private func close(_ peer: Peer) {
        guard peers.removeValue(forKey: peer.id) != nil else { return }
        if activePeer === peer {
            activePeer = nil
            lastAutoSwitchedPageID = nil
            status = listener == nil ? .disconnected : .waiting
        }
        if pairingPhoneID == peer.id {
            pairingPhoneID = nil
            pairingCode = nil
        }
        peer.connection.cancel()
        refreshPhones()
    }

    private func refreshPhones() {
        nearbyPhones = peers.values.compactMap { peer in
            guard let clientID = peer.clientID, activePeer !== peer else { return nil }
            let address: String
            if case .hostPort(let host, _) = peer.connection.endpoint { address = "\(host)" }
            else { address = "" }
            return NearbyPhone(id: peer.id, name: peer.name, address: address,
                               trusted: TrustedDeviceStore.shared.secret(for: clientID) != nil)
        }.sorted { ($0.name, $0.id.uuidString) < ($1.name, $1.id.uuidString) }
    }

    func selectPhone(_ id: UUID, pairAgain: Bool = false) {
        guard let peer = peers[id], let clientID = peer.clientID, let nonce = peer.nonce,
              peer !== activePeer, peer.session == nil else { return }
        cancelPairing()
        let remembered = pairAgain ? nil : TrustedDeviceStore.shared.secret(for: clientID)
        let secret = remembered ?? SecureDeckSession.newSecret()
        let hostNonce = SecureDeckSession.randomBytes()
        peer.session = SecureDeckSession(secret: secret, clientNonce: nonce, hostNonce: hostNonce)
        peer.secret = secret
        pairingPhoneID = id
        if remembered == nil {
            let hex = secret.map { String(format: "%02X", $0) }
            pairingCode = stride(from: 0, to: hex.count, by: 4)
                .map { hex[$0..<$0 + 4].joined() }
                .joined(separator: " ")
        }
        sendPlain(PairingChallenge(nonce: hostNonce, needsCode: remembered == nil), to: peer.connection)
        Task { @MainActor [weak self, weak peer] in
            try? await Task.sleep(for: .seconds(120))
            if let peer, self?.pairingPhoneID == peer.id { self?.close(peer) }
        }
    }

    func cancelPairing() {
        if let id = pairingPhoneID, let peer = peers[id] { close(peer) }
    }

    private func receive(on peer: Peer) {
        peer.connection.receiveMessage { [weak self, weak peer] data, context, _, error in
            let info = context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
            let opcode = (info as? NWProtocolWebSocket.Metadata)?.opcode
            Task { @MainActor in
                guard let self, let peer, self.peers[peer.id] != nil else { return }
                if error != nil || opcode == .close { self.close(peer); return }
                if let data, opcode == .text || opcode == .binary {
                    self.handleIncoming(data, isBinary: opcode == .binary, from: peer)
                }
                if self.peers[peer.id] != nil { self.receive(on: peer) }
            }
        }
    }

    private func handleIncoming(_ data: Data, isBinary: Bool, from peer: Peer) {
        if peer.clientID == nil {
            guard !isBinary, let command = try? JSONDecoder().decode(ClientCommand.self, from: data),
                  case .hello(let id, let name, let version, let rows, let nonce) = command else {
                close(peer)
                return
            }
            guard version == requiredProtocolVersion else {
                sendPlain(ServerMessage.versionMismatch(requiredVersion: requiredProtocolVersion), to: peer.connection)
                return
            }
            guard let uuid = UUID(uuidString: id), let nonce, nonce.count == 32,
                  !name.isEmpty, name.utf8.count <= 256 else { close(peer); return }
            let clientID = uuid.uuidString.lowercased()
            peer.clientID = clientID
            peer.name = name
            peer.rows = (2...4).contains(rows) ? rows : 2
            peer.nonce = nonce
            refreshPhones()
            sendPlain(ServerMessage.pairingPending, to: peer.connection)
            if activePeer == nil, pairingPhoneID == nil, preferredPhone == clientID,
               TrustedDeviceStore.shared.secret(for: clientID) != nil {
                selectPhone(peer.id)
            }
            return
        }

        guard isBinary, let session = peer.session, let plain = try? session.open(data) else {
            close(peer)
            return
        }
        if pairingPhoneID == peer.id {
            guard plain == Data("pair".utf8), let clientID = peer.clientID, let secret = peer.secret else {
                close(peer)
                return
            }
            if let activePeer { close(activePeer) }
            TrustedDeviceStore.shared.trust(clientID: clientID, deviceName: peer.name, secret: secret)
            preferredPhone = clientID
            pairingPhoneID = nil
            pairingCode = nil
            activePeer = peer
            status = .connected(deviceName: peer.name)
            refreshPhones()
            onGridRowsChanged?(peer.rows)
            send(.pairingApproved)
            sendAllPages()
            handleLockStateChange(RemoteUnlockManager.shared.isLocked)
            return
        }

        guard activePeer === peer, let command = try? JSONDecoder().decode(ClientCommand.self, from: plain) else {
            close(peer)
            return
        }
        switch command {
        case .triggerSlot(let pageID, let slotIndex):
            let isLocked = RemoteUnlockManager.shared.isLocked
            guard isLocked == (pageID == LockedPageProvider.lockedPageID) else { return }
            let page = isLocked ? LockedPageProvider.lockedPage : pagesProvider?().first { $0.id == pageID }
            guard let page, page.tiles.indices.contains(slotIndex), let tile = page.tiles[slotIndex] else { return }
            actionEngine.execute(tile.tileType)
        case .requestSync: sendAllPages()
        case .ping: send(.pong)
        case .hello: close(peer)
        }
    }

    // MARK: - Sending

    private func sendAllPages() {
        // Only send when there's actually an active paired session — avoids
        // queueing large payloads onto a connection that's mid-handshake or gone.
        guard case .connected = status else { return }
        #if DEBUG
        let start = CFAbsoluteTimeGetCurrent()
        #endif
        guard let pages = pagesProvider?() else { return }
        let populatedPages = pages.filter { page in 
            page.tiles.contains(where: { $0 != nil })
        }
        let pagesToSend = populatedPages.isEmpty && !pages.isEmpty ? [pages[0]] : populatedPages
        debugLog("Broadcasting \(pagesToSend.count) page(s) to client")
        // The phone renders integration tiles as shortcuts and sends page/slot IDs.
        let phonePages = pagesToSend.map { original in
            var page = original
            page.tiles = original.tiles.map { tile in
                guard var tile else { return nil }
                switch tile.tileType {
                case .obsControl, .discordControl: tile.tileType = .shortcut(name: tile.label)
                default: break
                }
                return tile
            }
            return page
        }
        send(.pageSync(phonePages))
        #if DEBUG
        let end = CFAbsoluteTimeGetCurrent()
        NSLog("MacDeck: sendAllPages took \((end - start) * 1000)ms")
        #endif
    }

    /// Tells the phone the Mac's current lock state, and switches it to the
    /// locked layout (or back to a normal page) to match. Called both when
    /// the lock state actually changes and right after a device connects,
    /// so a freshly-opened phone app is never showing a stale page.
    private func handleLockStateChange(_ isLocked: Bool) {
        guard case .connected = status else { return }
        debugLog("Lock state changed: isLocked=\(isLocked)")
        send(.lockStateChanged(isLocked: isLocked))
        if isLocked {
            send(.switchToPage(pageID: LockedPageProvider.lockedPageID))
        } else if let pages = pagesProvider?() {
            let populatedPages = pages.filter { page in 
                page.tiles.contains(where: { $0 != nil })
            }
            let targetPage = populatedPages.first { $0.id == DiscordCalls.pageID && DiscordCalls.shared.status == .active } ?? populatedPages.first ?? pages.first
            if let targetPage {
                send(.switchToPage(pageID: targetPage.id))
            }
        }
    }

    /// Auto-switches the phone to a "trigger" page (a per-app custom page,
    /// or the OBS/Discord page) when a matching app becomes frontmost.
    /// Never fires while the Mac is locked — the locked layout always wins
    /// — and only sends when the resolved target actually changes, so
    /// switching between two unrelated apps doesn't spam redundant
    /// `switchToPage` messages.
    private func handleFrontmostAppChange(_ bundleID: String?) {
        guard case .connected = status else { return }
        guard !RemoteUnlockManager.shared.isLocked else { return }
        guard let targetID = autoSwitchPageResolver?(bundleID) else { return }
        guard targetID != lastAutoSwitchedPageID else { return }
        lastAutoSwitchedPageID = targetID
        debugLog("Auto-switching to page \(targetID) for frontmost app \(bundleID ?? "nil")")
        send(.switchToPage(pageID: targetID))
        onAutoSwitchPage?(targetID)
    }

    func send(_ message: ServerMessage) {
        guard let peer = activePeer, let session = peer.session else { return }
        let connection = peer.connection
        queue.async {
            guard connection.state == .ready else { return }
            do {
                let data = try session.seal(JSONEncoder().encode(message))
                Self.sendFrame(data, opcode: .binary, on: connection)
            } catch {
                connection.cancel()
            }
        }
    }

    private func sendPlain(_ message: some Encodable, to connection: NWConnection) {
        guard let data = try? JSONEncoder().encode(message) else { return }
        queue.async { Self.sendFrame(data, opcode: .text, on: connection) }
    }

    private nonisolated static func sendFrame(_ data: Data, opcode: NWProtocolWebSocket.Opcode,
                                               on connection: NWConnection) {
        let metadata = NWProtocolWebSocket.Metadata(opcode: opcode)
        let context = NWConnection.ContentContext(identifier: UUID().uuidString, metadata: [metadata])
        connection.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { error in
            if error != nil { connection.cancel() }
        })
    }

    private var broadcastWorkItem: DispatchWorkItem?

    /// Call after editing the active page in the UI to push the update live.
    ///
    /// Debounced with a 150ms window — multiple rapid callers (e.g. a drag-drop
    /// that fires broadcastPageUpdate 4–5 times in one event) all collapse into a
    /// single send, preventing TCP congestion from simultaneous large payloads.
    func broadcastPageUpdate() {
        broadcastWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.debugLog("broadcastPageUpdate() executing")
            // Hop to main actor to satisfy @MainActor isolation on sendAllPages.
            Task { @MainActor [weak self] in self?.sendAllPages() }
        }
        broadcastWorkItem = work
        // Run on the network queue (not .main) so the debounce timer is decoupled
        // from SwiftUI render cycles and cannot interfere with view updates.
        queue.asyncAfter(deadline: .now() + 0.15, execute: work)
    }
}


