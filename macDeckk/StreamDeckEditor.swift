import AppKit
import Network

/// The local plugin can arrange existing keys. It cannot supply actions or press them.
@MainActor
final class StreamDeckEditor {
    private struct Placement: Decodable {
        let device: String
        let row: Int
        let column: Int
        let keyID: UUID
    }
    private struct Choice: Encodable {
        let id: UUID
        let page: String
        let slot: Int
        let label: String
        let image: Data?
    }
    private struct Panel: Hashable {
        let device: String
        let row: Int
        let column: Int
    }

    private let socket: URL
    private var listener: NWListener?
    private var client: NWConnection?
    var connected: Bool { client != nil }
    private var buffer = Data()
    private var sources: [DeckPage] = []
    private var saved: [UUID: DeckTile] = [:]
    private var rows = 2
    private var placements: [Placement] = []
    private var panelIDs: [Panel: UUID] = [:]
    private(set) var pages: [DeckPage] = []
    private(set) var status = "Waiting for the MacDeck Key plugin."
    var onChange: (() -> Void)?

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        socket = home.appendingPathComponent("Library/Caches/com.jk.MacDeck/editor/keys.sock")
    }

    func update(_ pages: [DeckPage], rows: Int) {
        self.rows = min(4, max(2, rows))
        sources = pages
        if client != nil { syncCatalog() }
    }

    func start() {
        guard listener == nil else { return }
        do {
            let folder = socket.deletingLastPathComponent()
            let files = FileManager.default
            try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let attrs = try files.attributesOfItem(atPath: folder.path)
            guard attrs[.type] as? FileAttributeType == .typeDirectory,
                  attrs[.ownerAccountID] as? UInt32 == geteuid(),
                  attrs[.posixPermissions] as? Int == 0o700,
                  socket.path.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path) else {
                throw DeckError("Unavailable plugin socket.")
            }
            if files.fileExists(atPath: socket.path) {
                guard isSocket else { throw DeckError("Invalid plugin socket.") }
                try files.removeItem(at: socket)
            }
            let parameters = NWParameters.tcp
            parameters.requiredLocalEndpoint = .unix(path: socket.path)
            let server = try NWListener(using: parameters)
            listener = server
            server.stateUpdateHandler = { [weak self, weak server] state in
                MainActor.assumeIsolated {
                    guard let self, let server, self.listener === server else { return }
                    if case .failed = state { self.stop(failed: true) }
                }
            }
            server.newConnectionHandler = { [weak self, weak server] connection in
                MainActor.assumeIsolated {
                    guard let self, let server, self.listener === server, self.client == nil else {
                        connection.cancel()
                        return
                    }
                    self.client = connection
                    connection.start(queue: .main)
                    self.receive(connection)
                    self.syncCatalog()
                }
            }
            server.start(queue: .main)
        } catch { stop(failed: true) }
    }

    private var isSocket: Bool {
        let attrs = try? FileManager.default.attributesOfItem(atPath: socket.path)
        return attrs?[.type] as? FileAttributeType == .typeSocket && attrs?[.ownerAccountID] as? UInt32 == geteuid()
    }

    func stop(failed: Bool = false) {
        if let listener {
            listener.cancel()
            self.listener = nil
            if isSocket { try? FileManager.default.removeItem(at: socket) }
        }
        disconnect(failed: failed)
    }

    private func disconnect(failed: Bool = false) {
        client?.cancel()
        client = nil
        buffer.removeAll()
        placements = []
        saved.removeAll()
        panelIDs = [:]
        pages = []
        status = failed ? "Can’t open the local plugin connection." : "Waiting for the MacDeck Key plugin."
        onChange?()
    }

    private func receive(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self, weak connection] data, _, done, error in
            MainActor.assumeIsolated {
                guard let self, let connection, self.client === connection else { return }
                guard let data, !done, error == nil else { self.disconnect(); return }
                self.buffer.append(data)
                while let end = self.buffer.firstIndex(of: 10) {
                    let line = self.buffer[..<end]
                    guard line.count <= 65536,
                          let keys = try? JSONDecoder().decode([Placement].self, from: line),
                          keys.count <= 128, keys.allSatisfy({
                              (0..<16).contains($0.row) && (0..<16).contains($0.column) && (1...128).contains($0.device.utf8.count)
                          }) else { self.disconnect(); return }
                    self.buffer.removeSubrange(...end)
                    let changed = Set(self.placements.map(\.keyID)) != Set(keys.map(\.keyID))
                    self.placements = keys
                    if changed { self.syncCatalog() } else { self.rebuild() }
                    guard self.client === connection else { return }
                }
                guard self.buffer.count <= 65536 else { self.disconnect(); return }
                self.receive(connection)
            }
        }
    }

    private func syncCatalog() {
        guard let client else { return }
        saved.removeAll(keepingCapacity: true)
        var choices: [Choice] = []
        let visible = Set(placements.map(\.keyID))
        for page in sources where page.pageNumber > 0 {
            for case let key? in page.tiles where key.tileType.isValid && key.validOptions {
                saved[key.id] = key
                let label = key.label.hasPrefix("MACRO|") ? "Keyboard shortcut" : key.label
                choices.append(Choice(id: key.id, page: String(page.name.prefix(80)), slot: key.slotIndex,
                                      label: label.isEmpty ? "Key \(key.slotIndex + 1)" : String(label.prefix(80)),
                                      image: visible.contains(key.id) ? face(key) : nil))
            }
        }
        guard var data = try? JSONEncoder().encode(choices), data.count < 4 * 1024 * 1024 else {
            disconnect(failed: true)
            return
        }
        data.append(10)
        client.send(content: data, completion: .contentProcessed { [weak self, weak client] error in
            guard error != nil else { return }
            MainActor.assumeIsolated {
                guard let self, let client, self.client === client else { return }
                self.disconnect()
            }
        })
        rebuild()
    }

    // Only rendered thumbnails of placed keys go to the plugin. Leave room for Elgato's title.
    private func face(_ key: DeckTile) -> Data? {
        var artwork = key.iconData
        if key.hasCustomIcon != true, case .tool(let tool) = key.tileType, tool.kind == .widget,
           let metric = DeckTool.Metric(rawValue: tool.target) {
            let symbol = switch metric {
            case .cpu: "cpu"
            case .memory: "memorychip"
            case .battery: "battery.75percent"
            case .download: "arrow.down.circle"
            case .upload: "arrow.up.circle"
            case .clock: "clock"
            }
            artwork = SFSymbolIconGenerator.generate(symbolName: symbol)
        }
        guard let data = artwork ?? SFSymbolIconGenerator.generate(symbolName: key.tileType.systemImageName),
              let image = TileImageCache.image(for: data) else { return nil }
        let size = CGSize(width: 112, height: 112)
        let face = NSImage(size: size, flipped: false) { bounds in
            NSColor(srgbRed: 0.098, green: 0.106, blue: 0.118, alpha: 1).setFill()
            bounds.fill()
            image.draw(in: CGRect(x: 20, y: 31, width: 72, height: 72))
            return true
        }
        return face.pngData(size: size)
    }

    private func rebuild() {
        let columns = DeckPage.columns(rows: rows)
        var panels: [Panel: DeckPage] = [:]
        var count = 0
        for item in placements {
            guard var key = saved[item.keyID] else { continue }
            let panel = Panel(device: item.device, row: item.row / rows, column: item.column / columns)
            if panels[panel] == nil {
                panels[panel] = DeckPage(id: panelIDs[panel] ?? UUID(), name: "Stream Deck", pageNumber: -20)
            }
            let slot = item.row % rows * columns + item.column % columns
            guard panels[panel]?.tiles[slot] == nil else { disconnect(); return }
            key.slotIndex = slot
            key.span = nil
            key.keyColor = nil
            panels[panel]?.tiles[slot] = key
            count += 1
        }
        panelIDs = panels.mapValues(\.id)
        pages = panels.sorted { ($0.key.device, $0.key.row, $0.key.column) < ($1.key.device, $1.key.row, $1.key.column) }
            .enumerated().map { index, panel in
                var page = panel.value
                if index > 0 { page.name += " \(index + 1)" }
                page.pageNumber -= index
                return page
            }
        status = count == 0 ? "MacDeck Key connected" : "MacDeck Key connected · \(count) \(count == 1 ? "key" : "keys")"
        onChange?()
    }
}
