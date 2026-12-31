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
import dnssd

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

    nonisolated static func localAddresses() -> [String] {
        let pattern = ["State:/Network/Interface/en[0-9]+/IPv4"] as CFArray
        let interfaces = SCDynamicStoreCopyMultiple(nil, nil, pattern) as? [String: [String: Any]] ?? [:]
        let addresses = interfaces.values.flatMap { $0["Addresses"] as? [String] ?? [] }
        return Set(addresses.filter(isLocalAddress)).sorted()
    }

    nonisolated static func isLocalAddress(_ value: String) -> Bool {
        guard let ip = IPv4Address(value) else { return false }
        let bytes = ip.rawValue
        return bytes[0] == 10 || bytes.starts(with: [192, 168]) || ip.isLinkLocal ||
            (bytes[0] == 172 && (16...31).contains(bytes[1]))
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
    var isConnected: Bool { activePeer != nil }

    /// Supplies the full list of pages setup by the user.
    var pagesProvider: (() -> [DeckPage])?
    
    /// Triggered when the client specifies its grid size.
    var onGridRowsChanged: ((Int) -> Void)?

    /// Resolves the page (if any) that should be auto-shown because a given
    /// app just became frontmost on the Mac — wired to
    /// `PageStore.autoSwitchPageID(forFrontmostBundleID:)` by MacDeckApp.
    var autoSwitchPageResolver: ((String?) -> UUID?)?

    /// Run-mode folder links navigate the Mac without interrupting the phone.
    var openLocalPage: ((UUID) -> Void)?
    @Published private(set) var phonePageID: UUID?
    var phoneRows: Int? { activePeer?.rows }
    private var lastPhonePage: (client: String, id: UUID)?

    func canShowOnPhone(_ page: DeckPage) -> Bool {
        guard let peer = activePeer, !RemoteUnlockManager.shared.isLocked else { return false }
        return page.hasKeys(rows: peer.rows)
    }

    /// Where TRIGGER_SLOT commands get routed. Defaults to the shared engine.
    var actionEngine: SystemActionEngine = .shared
    var selectedPageID: (() -> UUID?)?
    @Published private(set) var actionError: String?
    @Published private var running: [UUID: Task<Void, Never>] = [:]
    private var remoteRuns = Set<UUID>()
    private var secondSide = Set<UUID>()
    private var levels: [String: KeyState] = [:]
    private var mixing: [UUID: (fader: String?, remote: Bool, task: Task<Void, Never>)] = [:]
    private let monitor = DeckMonitor()
    private var readings: [String: KeyState] = [:]
    private let sounds = Soundboard()
    private var player: [String: KeyState] = [:]
    private var home: [String: KeyState] = [:]
    private var monitorTasks: [Task<Void, Never>] = []
    private var previewRows = 2
    enum Preview { case hidden, edit, run }
    var previewing = Preview.hidden {
        didSet { if oldValue != previewing { refreshMonitors() } }
    }
    private var unlockTask: Task<Void, Never>?

    let requiredProtocolVersion = 2

    struct NearbyPhone: Identifiable, Equatable {
        let id: UUID
        let name: String
        let address: String
        let trusted: Bool
    }

    nonisolated static func dockAddress(_ host: NWEndpoint.Host) -> IPv4Address? {
        let address: IPv4Address?
        switch host {
        case .ipv4(let ip): address = ip
        case .ipv6(let ip) where ip.isIPv4Mapped: address = ip.asIPv4
        default: return nil
        }
        guard let address, isLocalAddress(address.debugDescription) else { return nil }
        return address
    }

    private final class Peer {
        let connection: NWConnection
        let id = UUID()
        var clientID: String?
        var name = ""
        var rows = 2
        var supportsIconReuse = false
        var reportsPage = false
        var lastPages: [DeckPage] = []
        var visiblePage: UUID?
        var artworkRequest: Task<Void, Never>?
        var pendingArtwork: (revision: Int64, rows: Int, slots: Int, samples: Data?, product: String)?
        var coverRequest: Task<Void, Never>?
        var nextArtwork = ContinuousClock.now
        var nonce: Data?
        var supportsSharedDock = false
        var dockSuffix: String?
        var commitment: Data?
        var exchange: PairingExchange?
        var phoneConfirmed = false
        var session: SecureDeckSession?
        var secret: Data?
        private var dockRecords: DNSServiceRef?

        init(_ connection: NWConnection) { self.connection = connection }

        // The editor times out waiting for AAAA on an IPv4-only dock. Resolve both
        // families on this Mac only, using the authenticated socket's own address.
        @MainActor func setDockOnline(_ online: Bool) {
            guard online else {
                if let dockRecords { DNSServiceRefDeallocate(dockRecords) }
                dockRecords = nil
                return
            }
            guard dockRecords == nil, let dockSuffix, case .hostPort(let host, _) = connection.endpoint,
                  let ip = DeckNetworkManager.dockAddress(host),
                  let mapped = IPv6Address("::ffff:\(ip)") else { return }
            let name = "macdeck-md\(dockSuffix.lowercased()).local."
            var service: DNSServiceRef?
            guard DNSServiceCreateConnection(&service) == 0, let service else { return }
            func register(_ type: Int, _ address: Data) -> Bool {
                var record: DNSRecordRef?
                return address.withUnsafeBytes { bytes in
                    DNSServiceRegisterRecord(service, &record, DNSServiceFlags(kDNSServiceFlagsUnique),
                        kDNSServiceInterfaceIndexLocalOnly, name, UInt16(type), UInt16(kDNSServiceClass_IN),
                        UInt16(bytes.count), bytes.baseAddress, 30, { _, _, _, _, _ in }, nil) == 0
                }
            }
            guard DNSServiceSetDispatchQueue(service, .main) == 0,
                  register(kDNSServiceType_A, ip.rawValue), register(kDNSServiceType_AAAA, mapped.rawValue) else {
                DNSServiceRefDeallocate(service)
                return
            }
            dockRecords = service
        }

        func rowsWatching(_ pageID: UUID) -> Int {
            if let visiblePage { return visiblePage == pageID ? rows : 0 }
            // Legacy phones never report a page. Modern phones can be in the background.
            return reportsPage ? 0 : rows
        }
    }

    private struct PairingChallenge: Encodable {
        var type = "secureChallenge"
        let hostId = DeckNetworkManager.hostID
        let nonce: Data
        let needsCode: Bool
        var comparisonKey: Data? = nil
    }

    @Published private(set) var nearbyPhones: [NearbyPhone] = []
    @Published private(set) var pairingCode: String?
    @Published private(set) var comparisonDigits: String?
    @Published private(set) var computerConfirmed = false
    @Published private(set) var pairingPhoneID: UUID?

    private let serviceType = "_macdeck._tcp"
    private let port: NWEndpoint.Port = 62233
    private let queue = DispatchQueue(label: "com.macdeck.network")
    private let preferredPhoneKey = "MacDeckPreferredPhone"
    private var listener: NWListener?
    private var discoveryResponder: DispatchSourceRead?
    private var peers: [UUID: Peer] = [:]
    private var activePeer: Peer?
    private var lastAutoSwitchedPageID: UUID?
    private var preferredPhone: String? {
        get { UserDefaults.standard.string(forKey: preferredPhoneKey) }
        set { UserDefaults.standard.set(newValue, forKey: preferredPhoneKey) }
    }

    private var restartWorkItem: DispatchWorkItem?
    private var integrationSubscriptions = Set<AnyCancellable>()
    private weak var streamDeck: StreamDeckBridge?
    func observeIntegrations(in store: PageStore) {
        streamDeck = store.streamDeck
        actionEngine.browserMonitor = store.browserMonitor
        // Local Run mode needs the same lock handling, even while the listener is offline.
        RemoteUnlockManager.shared.$isLocked.removeDuplicates().dropFirst().sink { [weak self] locked in
            Task { @MainActor in self?.handleLockStateChange(locked) }
        }.store(in: &integrationSubscriptions)
        store.$gridRows.removeDuplicates().sink { [weak self] rows in
            self?.previewRows = rows
            if let self, self.previewing != .hidden { self.refreshMonitors() }
        }.store(in: &integrationSubscriptions)
        sounds.onChange = { [weak self] in
            self?.objectWillChange.send()
            self?.sendLivePage()
        }
        store.$selectedPageID.removeDuplicates().dropFirst().sink { [weak self] _ in
            // @Published emits before the editor selection has been assigned.
            guard let self, self.previewing != .hidden else { return }
            Task { @MainActor [weak self] in self?.refreshMonitors() }
        }.store(in: &integrationSubscriptions)
        let updates = Publishers.MergeMany([
            store.$pages.map { _ in () }.eraseToAnyPublisher(),
            store.streamDeck.$pages.map { _ in () }.eraseToAnyPublisher(),
            store.runningAppsMonitor.$runningAppsPage.map { _ in () }.eraseToAnyPublisher(),
            store.$showRunningAppsPage.map { _ in () }.eraseToAnyPublisher(),
            store.$showBrowserControlPage.map { _ in () }.eraseToAnyPublisher(),
            store.obsMonitor.$obsPage.map { _ in () }.eraseToAnyPublisher(),
            store.discordMonitor.$discordPage.map { _ in () }.eraseToAnyPublisher(),
            store.$showDiscordPage.map { _ in () }.eraseToAnyPublisher(),
            store.$showOBSPage.map { _ in () }.eraseToAnyPublisher()
        ])
        updates.sink { [weak self] in self?.broadcastPageUpdate() }.store(in: &integrationSubscriptions)
        store.$pages.sink { [weak self] pages in
            guard let self else { return }
            let keys = pages.flatMap { $0.tiles.compactMap { $0 } }
            secondSide.formIntersection(keys.map(\.id))
            var channels = Set<String>()
            for key in keys {
                var types = [key.tileType] + (key.bindings?.values.map(\.action) ?? [])
                if case .multiAction(let first, let other) = key.tileType {
                    types += (first + (other?.steps ?? [])).map(\.action)
                }
                for case .tool(let tool) in types where tool.kind == .volume { channels.insert(tool.target) }
            }
            Task { await AudioMixer.shared.retainChannels(channels) }
        }.store(in: &integrationSubscriptions)
        AppFrontmostMonitor.shared.$runningBundleIDs.dropFirst().sink { [weak self] _ in
            self?.objectWillChange.send()
            self?.broadcastPageUpdate()
        }.store(in: &integrationSubscriptions)
        var browserVisible = store.browserMonitor.browserPage != nil
        store.browserMonitor.$browserPage.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self, weak store] page in
                guard let self, store?.showBrowserControlPage == true else { return }
                let appeared = !browserVisible && page != nil
                browserVisible = page != nil
                if appeared, let page { self.showOnPhone(page.id) }
                else { self.sendAllPages() }
            }.store(in: &integrationSubscriptions)
        var hadCall = false
        DiscordCalls.shared.$page.receive(on: DispatchQueue.main).sink { [weak self, weak store] page in
            let hasCall = page != nil && DiscordCalls.shared.status == .active
            let appeared = !hadCall && hasCall
            hadCall = hasCall
            guard let self, let store, store.showDiscordPage else { return }
            self.sendAllPages()
            if appeared, !RemoteUnlockManager.shared.isLocked {
                self.showOnPhone(DiscordCalls.pageID)
            }
        }.store(in: &integrationSubscriptions)
    }

    private var frontmostAppCancellable: AnyCancellable?

    // MARK: - Lifecycle

    func start() {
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
                Task { @MainActor [weak self, weak listener] in
                    guard let self, let listener, self.listener === listener else { return }
                    self.handleListenerState(state)
                }
            }
            listener.newConnectionHandler = { [weak self, weak listener] connection in
                Task { @MainActor [weak self, weak listener] in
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
        running.values.forEach { $0.cancel() }
        mixing.values.forEach { $0.task.cancel() }
        listener?.cancel()
        listener = nil
        discoveryResponder?.cancel()
        discoveryResponder = nil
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
        case .ready:
            if discoveryResponder == nil {
                discoveryResponder = DiscoveryResponder.start(port: port.rawValue, hostID: Self.hostID,
                                                               name: Self.computerName, queue: queue)
            }
        case .failed(let error):
            NSLog("MacDeck: listener failed: \(error)")
            stop()
            scheduleRestart()
        default:
            break
        }
    }

    func handleNewConnection(_ connection: NWConnection) {
        guard peers.count < 32 else { connection.cancel(); return }
        let peer = Peer(connection)
        peers[peer.id] = peer
        connection.stateUpdateHandler = { [weak self, weak peer] state in
            Task { @MainActor [weak self, weak peer] in
                guard let self, let peer, self.peers[peer.id] != nil else { return }
                switch state {
                case .ready: self.receive(on: peer)
                case .failed, .cancelled: self.close(peer, transportEnded: true)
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

    private func close(_ peer: Peer, transportEnded: Bool = false) {
        guard peers.removeValue(forKey: peer.id) != nil else { return }
        let resume = activePeer === peer || (pairingPhoneID == peer.id && pairingCode == nil)
        if activePeer === peer {
            peer.setDockOnline(false)
            peer.artworkRequest?.cancel()
            peer.coverRequest?.cancel()
            for id in remoteRuns { running[id]?.cancel() }
            for request in mixing.values where request.remote { request.task.cancel() }
            unlockTask?.cancel()
            activePeer = nil
            phonePageID = nil
            refreshMonitors()
            lastAutoSwitchedPageID = nil
            status = listener == nil ? .disconnected : .waiting
        }
        if pairingPhoneID == peer.id {
            clearPairing()
        }
        peer.connection.cancel()
        refreshPhones()
        // A reconnect can send HELLO before the old socket finishes closing.
        if transportEnded, resume, let clientID = peer.clientID { resumePreferred(clientID) }
    }

    private func resumePreferred(_ clientID: String) {
        guard activePeer == nil, pairingPhoneID == nil, preferredPhone == clientID,
              let waiting = peers.values.first(where: { $0.clientID == clientID && $0.session == nil }),
              TrustedDeviceStore.shared.secret(for: clientID) != nil else { return }
        selectPhone(waiting.id)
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
              peer !== activePeer, peer.session == nil, pairingPhoneID != id else { return }
        cancelPairing()
        let remembered = pairAgain ? nil : TrustedDeviceStore.shared.secret(for: clientID)
        pairingPhoneID = id
        Task { @MainActor [weak self, weak peer] in
            try? await Task.sleep(for: .seconds(120))
            if let peer, self?.pairingPhoneID == peer.id { self?.close(peer) }
        }
        if remembered == nil, peer.commitment != nil {
            let exchange = PairingExchange()
            peer.exchange = exchange
            sendPlain(PairingChallenge(nonce: exchange.nonce, needsCode: true, comparisonKey: exchange.publicKey),
                      to: peer.connection)
            return
        }
        let secret = remembered ?? SecureDeckSession.newSecret()
        let hostNonce = SecureDeckSession.randomBytes()
        peer.session = SecureDeckSession(secret: secret, clientNonce: nonce, hostNonce: hostNonce)
        peer.secret = secret
        if remembered == nil {
            let hex = secret.map { String(format: "%02X", $0) }
            pairingCode = stride(from: 0, to: hex.count, by: 4)
                .map { hex[$0..<$0 + 4].joined() }
                .joined(separator: " ")
        }
        sendPlain(PairingChallenge(nonce: hostNonce, needsCode: remembered == nil), to: peer.connection)
    }

    private func clearPairing() {
        pairingPhoneID = nil
        pairingCode = nil
        comparisonDigits = nil
        computerConfirmed = false
    }

    func confirmPairing(_ id: UUID, digits: String) {
        guard pairingPhoneID == id, comparisonDigits == digits, let peer = peers[id] else { return }
        computerConfirmed = true
        activateIfReady(peer)
    }

    private func activateIfReady(_ peer: Peer) {
        guard pairingPhoneID == peer.id, peer.phoneConfirmed, comparisonDigits == nil || computerConfirmed,
              let clientID = peer.clientID, let secret = peer.secret else { return }
        if let activePeer { close(activePeer) }
        TrustedDeviceStore.shared.trust(clientID: clientID, deviceName: peer.name, secret: secret)
        // The dock belongs to the host. Authentication and navigation stay per client.
        let defaults = UserDefaults.standard
        let key = "MacDeckSharedDockSuffix"
        let local = StreamDeckBridge.deviceSuffix(clientID)
        if defaults.string(forKey: key) == nil { defaults.set(local, forKey: key) }
        peer.dockSuffix = peer.supportsSharedDock ? defaults.string(forKey: key) : local
        preferredPhone = clientID
        clearPairing()
        activePeer = peer
        status = .connected(deviceName: peer.name)
        refreshPhones()
        let saved = UserDefaults.standard.integer(forKey: "MacDeckGridRows")
        if peer.commitment != nil, (2...4).contains(saved) { peer.rows = saved }
        onGridRowsChanged?(peer.rows)
        send(.pairingApproved)
        if peer.commitment != nil { send(.gridLayout(peer.rows, dockSuffix: peer.supportsSharedDock ? peer.dockSuffix : nil)) }
        handleLockStateChange(RemoteUnlockManager.shared.isLocked)
    }

    func setGridRows(_ rows: Int) {
        guard (2...4).contains(rows) else { return }
        UserDefaults.standard.set(rows, forKey: "MacDeckGridRows")
        onGridRowsChanged?(rows)
        guard let peer = activePeer, peer.commitment != nil else { return }
        peer.rows = rows
        send(.gridLayout(rows))
        sendAllPages(force: true)
        refreshMonitors()
    }

    func cancelPairing() {
        if let id = pairingPhoneID, let peer = peers[id] { close(peer) }
    }

    private func receive(on peer: Peer) {
        peer.connection.receiveMessage { [weak self, weak peer] data, context, _, error in
            let info = context?.protocolMetadata(definition: NWProtocolWebSocket.definition)
            let opcode = (info as? NWProtocolWebSocket.Metadata)?.opcode
            Task { @MainActor [weak self, weak peer] in
                guard let self, let peer, self.peers[peer.id] != nil else { return }
                if error != nil || opcode == .close { self.close(peer, transportEnded: true); return }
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
                  case .hello(let id, let name, let version, let rows, let nonce, let supportsIconReuse, let reportsPage, let commitment, let shared) = command else {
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
            if let commitment, commitment.count != 32 { close(peer); return }
            peer.commitment = commitment
            peer.supportsSharedDock = shared && commitment != nil
            peer.nonce = nonce
            peer.supportsIconReuse = supportsIconReuse
            peer.reportsPage = reportsPage
            refreshPhones()
            sendPlain(ServerMessage.pairingPending, to: peer.connection)
            resumePreferred(clientID)
            return
        }

        if let exchange = peer.exchange {
            peer.exchange = nil
            guard isBinary, pairingPhoneID == peer.id, let nonce = peer.nonce, let commitment = peer.commitment,
                  let result = try? exchange.finish(data, commitment: commitment, clientNonce: nonce) else {
                close(peer)
                return
            }
            peer.secret = result.secret
            peer.session = SecureDeckSession(secret: result.secret, clientNonce: nonce, hostNonce: exchange.nonce)
            comparisonDigits = result.digits
            return
        }
        guard isBinary, let session = peer.session, let plain = try? session.open(data) else {
            close(peer)
            return
        }
        if pairingPhoneID == peer.id {
            guard plain == Data("pair".utf8), !peer.phoneConfirmed else { close(peer); return }
            peer.phoneConfirmed = true
            activateIfReady(peer)
            return
        }

        guard activePeer === peer, let command = try? JSONDecoder().decode(ClientCommand.self, from: plain) else {
            close(peer)
            return
        }
        switch command {
        case .triggerSlot(let pageID, let slot, let tileID):
            guard (0..<peer.rows * 5).contains(slot) else { return }
            if pageID == LockedPageProvider.lockedPageID {
                trigger(pageID: pageID, slot: slot, tileID: tileID, fromPhone: true)
                return
            }
            // Legacy clients omit tileID. They may only press the key that was last sent.
            guard let sent = peer.lastPages.first(where: { $0.id == pageID })?.key(at: slot, matching: tileID) else {
                if !RemoteUnlockManager.shared.isLocked { send(.error(message: "That key changed. Try again.")) }
                return
            }
            trigger(pageID: pageID, slot: slot, tileID: sent.id, fromPhone: true)
        case .pageVisible(let id, let revision, let slots, let samples, let dockOnline, let deckPID):
            guard !RemoteUnlockManager.shared.isLocked else { return }
            if let dockOnline, peer.reportsPage {
                peer.setDockOnline(dockOnline)
                return
            }
            if id == nil, let revision, peer.reportsPage, let suffix = peer.dockSuffix, let streamDeck,
               peer.nextArtwork <= .now, let rows = StreamDeckPanel.rows(for: samples, fallback: peer.rows),
               let product = StreamDeckPanel.product(rows: rows, pid: deckPID) {
                peer.nextArtwork = .now + .milliseconds(90)
                // A meter can change faster than the editor returns a page. Finish the current
                // lookup, then fetch the most recent pending batch without starving static keys.
                let busy = peer.artworkRequest.map { !$0.isCancelled } ?? false
                var mask = slots ?? 0x7fff
                if busy, let pending = peer.pendingArtwork, pending.product == product { mask |= pending.slots }
                peer.pendingArtwork = (revision, rows, mask, samples, product)
                if !busy {
                    peer.artworkRequest = Task { [weak self, weak peer] in
                        guard let peer else { return }
                        defer { if !Task.isCancelled { peer.artworkRequest = nil } }
                        while !Task.isCancelled, let (revision, rows, slots, samples, product) = peer.pendingArtwork {
                            peer.pendingArtwork = nil
                            let keys = await streamDeck.artwork(suffix: suffix, product: product, rows: rows, slots: slots, samples: samples)
                            guard !Task.isCancelled, self?.activePeer === peer,
                                  peer.visiblePage == nil, !RemoteUnlockManager.shared.isLocked else { return }
                            if keys.isEmpty { continue }
                            self?.send(.keyArtwork(revision, keys))
                            let covers = keys.filter { $0.background != nil }
                            guard !covers.isEmpty else { continue }
                            peer.coverRequest?.cancel()
                            peer.coverRequest = Task { [weak self, weak peer] in
                                for var key in covers {
                                    guard let thumbnail = key.background, !Task.isCancelled else { return }
                                    guard let original = await SpotifyBridge.shared.keyCover(thumbnail, source: key.coverSource) else { continue }
                                    guard let peer, self?.activePeer === peer, !Task.isCancelled,
                                          peer.visiblePage == nil, !RemoteUnlockManager.shared.isLocked else { return }
                                    key.background = original
                                    self?.send(.keyArtwork(revision, [key]))
                                }
                            }
                        }
                    }
                }
            }
            guard id != peer.visiblePage else { return }
            if let id {
                guard let page = peer.lastPages.first(where: { $0.id == id }) else { return }
                peer.artworkRequest?.cancel()
                peer.coverRequest?.cancel()
                if page.pageNumber > 0, let client = peer.clientID {
                    lastPhonePage = (client, id)
                }
            } else if !peer.reportsPage { return }
            peer.visiblePage = id
            phonePageID = id
            refreshMonitors()
            sendLivePage()
        case .keyInput(let pageID, let slot, let tileID, let request):
            guard let sent = peer.lastPages.first(where: { $0.id == pageID })?.key(at: slot, matching: tileID),
                  sent.gestureLabels?[request.kind] != nil || (sent.control == "trackpad" && request.validPointer) else { return }
            input(request, pageID: pageID, slot: slot, tileID: tileID, fromPhone: true)
        case .setLevel(let pageID, let slot, let tileID, let value):
            guard peer.lastPages.first(where: { $0.id == pageID })?.key(at: slot, matching: tileID)?.control != nil else { return }
            setLevel(value, pageID: pageID, slot: slot, tileID: tileID, fromPhone: true)
        case .setGrid(let rows):
            guard peer.commitment != nil, !RemoteUnlockManager.shared.isLocked else { return }
            setGridRows(rows)
        case .requestSync: sendAllPages(force: true)
        case .ping: send(.pong)
        case .hello: close(peer)
        }
    }

    func display(_ original: DeckTile) -> DeckTile {
        var tile = original
        switch tile.tileType {
        case .multiAction(_, let alternate):
            if let alternate, secondSide.contains(tile.id) { tile.customLabel = alternate.label }
            if running[tile.id] != nil { tile.detail = "Running" }
        case .tool(let tool) where tool.kind == .home:
            tile.detail = home[tool.target]?.detail ?? "Set up"
        case .tool(let tool) where tool.kind == .spotify:
            let state = player[tool.option]
            tile.detail = state?.detail ?? (tool.option == "playPause" ? "Open Spotify" : nil)
            tile.progress = state?.progress
            if let artwork = state?.artwork, tile.hasCustomIcon != true { tile.iconData = artwork }
        case .tool(let tool) where tool.kind == .widget:
            let state = readings[tool.target]
            tile.detail = state?.detail ?? "…"
            tile.samples = state?.samples
        case .tool(let tool) where tool.kind == .volume:
            let state = levels[tool.target]
            tile.detail = state?.detail ?? (tool.target == "system" ? "Unavailable" : "No audio")
            tile.control = tool.acceptsLevel ? tool.option : nil
            tile.level = state?.level
        case .systemControl(.mute), .systemControl(.volumeUp), .systemControl(.volumeDown):
            tile.detail = levels["system"]?.detail
        default: break
        }
        return tile
    }

    func isActive(_ tile: DeckTile) -> Bool {
        if case .app(let id, _) = tile.tileType { return AppFrontmostMonitor.shared.isRunning(id) }
        if case .tool(let tool) = tile.tileType, tool.kind == .home { return home[tool.target]?.active == true }
        if case .tool(let tool) = tile.tileType, tool.kind == .spotify { return player[tool.option]?.active == true }
        if case .tool(let tool) = tile.tileType, tool.kind == .sound { return sounds.playing(tool.target) }
        if case .tool(let tool) = tile.tileType, tool.kind == .volume { return levels[tool.target]?.active == true }
        if case .systemControl(.mute) = tile.tileType { return levels["system"]?.active == true }
        if case .obsControl(let action) = tile.tileType, OBSControlManager.shared.isConnected {
            let obs = OBSControlManager.shared
            switch action {
            case .toggleRecording, .startRecording: return obs.isRecording
            case .toggleStreaming: return obs.isStreaming
            case .toggleReplayBuffer: return obs.isReplayBufferActive
            case .switchScene(let name): return obs.currentScene == name
            default: break
            }
        }
        if secondSide.contains(tile.id) { return true }
        if case .systemControl(.screenRecord) = tile.tileType { return actionEngine.isRecording }
        if case .systemControl(.keepAwake) = tile.tileType { return actionEngine.isKeepAwakeActive }
        return running[tile.id] != nil || tile.isActive == true
    }

    func trigger(pageID: UUID, slot: Int, tileID: UUID?, fromPhone: Bool = false) {
        let locked = RemoteUnlockManager.shared.isLocked
        guard locked == (pageID == LockedPageProvider.lockedPageID), !locked || fromPhone else { return }
        let page = locked ? LockedPageProvider.lockedPage : pagesProvider?().first { $0.id == pageID }
        guard let key = page?.key(at: slot, matching: tileID) else {
            if fromPhone {
                send(.error(message: "That key changed. Try again."))
                sendAllPages()
            }
            return
        }
        actionError = nil
        if let streamDeck, streamDeck.isMCPPage(pageID) {
            Task { [weak peer = activePeer] in
                guard !fromPhone || (peer != nil && activePeer === peer) else { return }
                do { try await streamDeck.press(key.id) }
                catch {
                    let message = "Couldn’t run that Stream Deck action. Check MCP Deck on your Mac."
                    if !fromPhone { actionError = message }
                    else if activePeer === peer { send(.error(message: message)) }
                }
            }
            return
        }
        switch key.tileType {
        case .systemControl(.unlockMac):
            guard locked, unlockTask == nil else { return }
            unlockTask = Task { [weak self] in
                defer { self?.unlockTask = nil }
                if !(await RemoteUnlockManager.shared.attemptUnlock()), !Task.isCancelled {
                    self?.send(.error(message: "Unlock unavailable. Check MacDeck settings on your Mac."))
                }
            }
        case .pageLink(let id, _):
            guard let target = pagesProvider?().first(where: { $0.id == id }) else { return }
            if !fromPhone { openLocalPage?(id) }
            else if canShowOnPhone(target) { showOnPhone(id) }
            else { send(.error(message: "This page has no keys in your phone layout.")) }
        case .multiAction(let first, let alternate):
            guard key.tileType.isValid else { return }
            let steps = secondSide.contains(key.id) ? alternate?.steps ?? first : first
            if let task = running[key.id] {
                task.cancel()
                return
            }
            if fromPhone { remoteRuns.insert(key.id) }
            running[key.id] = Task { [weak self] in
                defer {
                    self?.remoteRuns.remove(key.id)
                    self?.running[key.id] = nil
                    self?.sendAllPages()
                }
                let succeeded = await DeckStep.run(steps, minimum: alternate == nil ? 2 : 1) { action in
                    guard let self, !RemoteUnlockManager.shared.isLocked,
                          let source = self.pagesProvider?().first(where: { $0.id == pageID }),
                          source.key(at: slot, matching: key.id)?.tileType == key.tileType else { return false }
                    // Recording stays active until another press. Other steps wait for their result.
                    if action == .systemControl(action: .screenRecord) {
                        return self.execute(action, fromPhone: fromPhone)
                    }
                    let (result, finish) = AsyncStream<Bool>.makeStream()
                    guard self.execute(action, fromPhone: fromPhone, finish: finish),
                          await result.first(where: { _ in true }) == true else { return false }
                    await self.actionEngine.finishKeyPresses()
                    return true
                }
                if succeeded, alternate != nil, let self, !RemoteUnlockManager.shared.isLocked,
                   let page = self.pagesProvider?().first(where: { $0.id == pageID }),
                   page.key(at: slot, matching: key.id)?.tileType == key.tileType {
                    self.secondSide.formSymmetricDifference([key.id])
                }
            }
            sendAllPages()
        default:
            _ = execute(key.tileType, fromPhone: fromPhone)
        }
    }

    func input(_ request: KeyInput, pageID: UUID, slot: Int, tileID: UUID, fromPhone: Bool = false) {
        guard !RemoteUnlockManager.shared.isLocked,
              let page = pagesProvider?().first(where: { $0.id == pageID }),
              let key = page.key(at: slot, matching: tileID), key.validOptions else { return }
        if let step = key.bindings?[request.kind], request.dx == 0, request.dy == 0 {
            actionError = nil
            _ = execute(step.action, fromPhone: fromPhone)
        } else if fromPhone, key.isTrackpad, request.validPointer, let error = actionEngine.pointer(request) {
            if request.kind != "move" && request.kind != "scroll" { send(.error(message: error)) }
        }
    }

    func setLevel(_ value: Int, pageID: UUID, slot: Int, tileID: UUID, fromPhone: Bool = false) {
        guard (0...100).contains(value), !RemoteUnlockManager.shared.isLocked,
              let page = pagesProvider?().first(where: { $0.id == pageID }),
              let key = page.key(at: slot, matching: tileID),
              case .tool(let tool) = key.tileType, tool.acceptsLevel else { return }
        _ = execute(key.tileType, fromPhone: fromPhone, level: value)
    }

    private func execute(_ type: TileType, fromPhone: Bool, level: Int? = nil, finish: AsyncStream<Bool>.Continuation? = nil) -> Bool {
        let completed: @MainActor (String?) -> Void = { [weak self, weak peer = activePeer] failure in
            if let finish {
                let result = finish.yield(failure == nil)
                finish.finish()
                if case .terminated = result { return } // The sequence was cancelled while awaiting a reply.
            }
            guard let self else { return }
            if let failure {
                if fromPhone {
                    if peer != nil && self.activePeer === peer { self.send(.error(message: failure)) }
                } else { self.actionError = failure }
            }
            if type == .systemControl(action: .screenRecord) {
                self.objectWillChange.send()
                self.sendAllPages()
            }
        }
        if case .tool(let tool) = type, tool.kind == .home {
            Task {
                do {
                    try await HomeBridge.shared.perform(tool)
                    completed(nil)
                    refreshMonitors(force: true)
                } catch { completed("Home Assistant unavailable. Check the connection and entity in the editor.") }
            }
            return true
        }
        if case .tool(let tool) = type, tool.kind == .spotify, tool.isValid {
            Task {
                do {
                    try await SpotifyBridge.shared.press(tool.option)
                    completed(nil)
                    refreshMonitors(force: true)
                } catch { completed(error.localizedDescription) }
            }
            return true
        }
        if case .tool(let tool) = type, tool.kind == .sound {
            do { try sounds.press(tool); completed(nil); return true }
            catch { completed(error.localizedDescription); return false }
        }
        if case .tool(let tool) = type, tool.kind == .widget {
            refreshMonitors(force: true)
            completed(nil)
            return true
        }
        if case .tool(let tool) = type, tool.kind == .volume, tool.isValid {
            // When Core Audio waits for consent, keep only the latest drag per channel.
            if level != nil {
                for (id, request) in mixing where request.fader == tool.target {
                    request.task.cancel()
                    mixing[id] = nil
                }
            }
            let id = UUID()
            let task = Task {
                defer { mixing[id] = nil }
                do {
                    try Task.checkCancellation()
                    let state = try await AudioMixer.shared.change(tool.target, level: level)
                    try Task.checkCancellation()
                    if levels[tool.target] != state {
                        objectWillChange.send()
                        levels[tool.target] = state
                        sendLivePage()
                    }
                    completed(nil)
                } catch {
                    if Task.isCancelled { finish?.finish() }
                    else { completed(error.localizedDescription) }
                }
            }
            mixing[id] = (level == nil ? nil : tool.target, fromPhone, task)
            finish?.onTermination = { if case .cancelled = $0 { task.cancel() } }
            return true
        }
        let error = actionEngine.execute(type, onFinish: completed)
        if let failure = error {
            finish?.finish()
            if fromPhone { send(.error(message: failure)) }
            else { actionError = failure }
            return false
        }
        if type == .systemControl(action: .keepAwake) || type == .systemControl(action: .screenRecord) {
            objectWillChange.send()
            sendAllPages()
        }
        return true
    }

    private var lastSources = Set<DeckTool>()
    private func refreshMonitors(force: Bool = false) {
        var sources = Set<DeckTool>()
        if !RemoteUnlockManager.shared.isLocked, activePeer != nil || previewing != .hidden, let pages = pagesProvider?() {
            let selected = selectedPageID?()
            for page in pages {
                let localRows = page.id == selected ? previewRows : 0
                let rows = max(previewing == .run ? localRows : 0, activePeer?.rowsWatching(page.id) ?? 0)
                if previewing == .edit && localRows > rows {
                    for case let key? in page.tiles.prefix(localRows * 5).dropFirst(rows * 5) {
                        if case .tool(let tool) = key.tileType, tool.kind == .widget { sources.insert(tool) }
                    }
                }
                guard rows > 0 else { continue }
                for case let key? in page.tiles.prefix(rows * 5) {
                    switch key.tileType {
                    case .tool(let tool) where [.home, .spotify, .widget, .volume].contains(tool.kind):
                        sources.insert(tool)
                    case .systemControl(.mute), .systemControl(.volumeUp), .systemControl(.volumeDown):
                        sources.insert(DeckTool(kind: .volume, target: "system", option: "mute"))
                    default: break
                    }
                }
            }
        }
        guard force || sources != lastSources else { return }
        lastSources = sources
        monitorTasks.forEach { $0.cancel() }
        monitorTasks.removeAll(keepingCapacity: true)
        let targets = Set(sources.filter { $0.kind == .volume }.map(\.target))
        let metrics = Set(sources.filter { $0.kind == .widget }.compactMap { DeckTool.Metric(rawValue: $0.target) })
        let spotify = Set(sources.filter { $0.kind == .spotify }.map(\.option))
        let entities = Set(sources.filter { $0.kind == .home }.map(\.target))
        if !entities.isEmpty {
            poll(\.home, every: .seconds(5)) { await HomeBridge.shared.states(entities) }
        }
        if !spotify.isDisjoint(with: ["playPause", "repeat", "shuffle"]) {
            poll(\.player, whenEmpty: .seconds(4)) { await SpotifyBridge.shared.snapshot(spotify) }
        }
        if !targets.isEmpty {
            poll(\.levels) { await AudioMixer.shared.snapshot(targets) }
        }
        if !metrics.isEmpty {
            poll(\.readings) { [monitor] in await monitor.snapshot(metrics) }
        }
    }

    // A permission prompt or a slow integration must not delay unrelated keys.
    private func poll<Value: Equatable>(_ field: ReferenceWritableKeyPath<DeckNetworkManager, [String: Value]>,
                                        every interval: Duration = .seconds(1), whenEmpty: Duration? = nil,
                                        read: @escaping @MainActor () async -> [String: Value]) {
        monitorTasks.append(Task { [weak self] in
            while !Task.isCancelled, self != nil {
                let next = await read()
                guard !Task.isCancelled else { return }
                if self?[keyPath: field] != next {
                    self?.objectWillChange.send()
                    self?[keyPath: field] = next
                    self?.sendLivePage()
                }
                try? await Task.sleep(for: next.isEmpty ? whenEmpty ?? interval : interval)
            }
        })
    }

    // MARK: - Sending

    private func showOnPhone(_ id: UUID, force: Bool = false) {
        guard !RemoteUnlockManager.shared.isLocked else { return }
        sendAllPages(force: force)
        if activePeer?.lastPages.contains(where: { $0.id == id }) == true {
            send(.switchToPage(pageID: id))
        }
    }

    func syncToPhone() {
        if let id = selectedPageID?() { showOnPhone(id, force: true) }
    }

    private func sendLivePage() {
        guard let peer = activePeer, !RemoteUnlockManager.shared.isLocked else { return }
        if peer.reportsPage && peer.visiblePage == nil { return }
        guard let id = peer.visiblePage, let index = peer.lastPages.firstIndex(where: { $0.id == id }),
              let source = pagesProvider?().first(where: { $0.id == id }), source.hasKeys(rows: peer.rows) else { return sendAllPages() }
        let page = source.phonePage(rows: peer.rows, active: isActive, display: display)
        let previous = peer.lastPages[index]
        guard page != previous else { return }
        send(.pageSync([peer.supportsIconReuse ? page.reusingArtwork(from: previous) : page], partial: true))
        peer.lastPages[index] = page
    }

    private func sendAllPages(force: Bool = false) {
        guard let peer = activePeer, !RemoteUnlockManager.shared.isLocked,
              let pages = pagesProvider?() else { return }
        let visible = pages.compactMap { page in
            page.hasKeys(rows: peer.rows) ? page.phonePage(rows: peer.rows, active: isActive, display: display) : nil
        }
        if let id = peer.visiblePage, !visible.contains(where: { $0.id == id }) {
            peer.visiblePage = nil
            phonePageID = nil
            refreshMonitors()
        }
        guard force || visible != peer.lastPages else { return }
        let update = ServerMessage.pageUpdate(visible, previous: force ? [] : peer.lastPages,
                                              reuseIcons: peer.supportsIconReuse, partial: peer.visiblePage != nil)
        send(update)
        peer.lastPages = visible
    }

    /// Tells the phone the Mac's current lock state, and switches it to the
    /// locked layout (or back to a normal page) to match. Called both when
    /// the lock state actually changes and right after a device connects,
    /// so a freshly-opened phone app is never showing a stale page.
    private func handleLockStateChange(_ isLocked: Bool) {
        if isLocked {
            running.values.forEach { $0.cancel() }
            mixing.values.forEach { $0.task.cancel() }
        }
        refreshMonitors(force: true)
        guard let peer = activePeer else { return }
        send(.lockStateChanged(isLocked: isLocked))
        if isLocked {
            peer.setDockOnline(false)
            peer.artworkRequest?.cancel()
            peer.coverRequest?.cancel()
            peer.lastPages = []
            peer.visiblePage = nil
            phonePageID = nil
            send(.switchToPage(pageID: LockedPageProvider.lockedPageID))
        } else {
            sendAllPages(force: true)
            let automatic = autoSwitchPageResolver?(AppFrontmostMonitor.shared.frontmostBundleID)
            let remembered = lastPhonePage?.client == peer.clientID ? lastPhonePage?.id : nil
            let candidates = [DiscordCalls.shared.status == .active ? DiscordCalls.pageID : nil,
                              automatic, remembered, peer.lastPages.first { $0.pageNumber > 0 }?.id]
            let target = candidates.compactMap { $0 }.first { id in peer.lastPages.contains { $0.id == id } }
                ?? peer.lastPages.first?.id
            if let target { send(.switchToPage(pageID: target)) }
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
        guard let targetID = autoSwitchPageResolver?(bundleID) else {
            lastAutoSwitchedPageID = nil
            return
        }
        guard targetID != lastAutoSwitchedPageID else { return }
        lastAutoSwitchedPageID = targetID
        debugLog("Auto-switching to page \(targetID) for frontmost app \(bundleID ?? "nil")")
        showOnPhone(targetID)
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
            Task { @MainActor [weak self] in self?.refreshMonitors(); self?.sendAllPages() }
        }
        broadcastWorkItem = work
        // Run on the network queue (not .main) so the debounce timer is decoupled
        // from SwiftUI render cycles and cannot interfere with view updates.
        queue.asyncAfter(deadline: .now() + 0.15, execute: work)
    }
}


