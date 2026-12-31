import Foundation
import Combine
import CryptoKit

/// Saved keys arranged in the editor and Elgato's optional executable MCP Deck.
@MainActor
final class StreamDeckBridge: ObservableObject {
    @Published private(set) var pages: [DeckPage] = []
    @Published private(set) var editorStatus = ""
    @Published private(set) var status = ""
    @Published var enabled = UserDefaults.standard.bool(forKey: "macdeck.streamDeck") {
        didSet {
            guard oldValue != enabled else { return }
            UserDefaults.standard.set(enabled, forKey: "macdeck.streamDeck")
            updateConnection()
        }
    }

    private let endpoint: URL
    private var poll: Task<Void, Never>?
    private var connection: StreamDeckConnection?
    private var targets: [UUID: String] = [:]
    private var mcpPages: [DeckPage] = []
    let editor: StreamDeckEditor?

    init(port: UInt16 = 29001, editor: StreamDeckEditor? = nil) {
        endpoint = URL(string: "http://127.0.0.1:\(port)/mcp")!
        self.editor = editor
        editor?.onChange = { [weak self] in self?.publishPages() }
        if enabled { updateConnection() }
    }

    func isMCPPage(_ id: UUID) -> Bool { mcpPages.contains { $0.id == id } }

    private func publishPages() {
        if let editor, editorStatus != editor.status { editorStatus = editor.status }
        var next = editor?.pages ?? []
        if next.isEmpty {
            next = mcpPages
        } else {
            for var page in mcpPages {
                page.name = page.name.replacingOccurrences(of: "Stream Deck", with: "MCP Deck")
                next.append(page)
            }
        }
        if pages != next { pages = next }
    }

    private func updateConnection() {
        stop()
        guard enabled else { return }
        editor?.start()
        status = "Connecting…"
        poll = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                if !RemoteUnlockManager.shared.isLocked { await self?.refresh() }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    func stop() {
        poll?.cancel()
        poll = nil
        connection?.close()
        connection = nil
        editor?.stop()
        clearKeys()
    }

    private func clearKeys() {
        targets.removeAll()
        mcpPages = []
        publishPages()
    }

    func refresh() async {
        guard enabled else { return }
        let client = connection ?? StreamDeckConnection(endpoint: endpoint)
        connection = client
        do {
            let list = try await client.actions()
            guard connection === client, !Task.isCancelled else { return }
            var next: [DeckPage] = []
            var actions: [UUID: String] = [:]
            for (index, item) in list.enumerated() {
                let slot = index % 10
                let number = index / 10
                let old = mcpPages.indices.contains(number) ? mcpPages[number] : nil
                if slot == 0 {
                    let name = number == 0 ? "Stream Deck" : "Stream Deck \(number + 1)"
                    next.append(DeckPage(id: old?.id ?? UUID(), name: name, pageNumber: -10 - number))
                }
                let key: DeckTile
                if let previous = old?.tiles[slot], targets[previous.id] == item.id, previous.label == item.title {
                    key = previous
                } else {
                    key = DeckTile(slotIndex: slot, tileType: .shortcut(name: item.title),
                                   iconData: SFSymbolIconGenerator.generate(symbolName: "\(index + 1).square"))
                }
                actions[key.id] = item.id
                next[number].tiles[slot] = key
            }
            targets = actions
            mcpPages = next
            publishPages()
            let text = list.isEmpty ? "Connected · Add keys to MCP Deck." : "Connected · \(list.count) \(list.count == 1 ? "key" : "keys")"
            if status != text { status = text }
        } catch is StreamDeckConnection.NoDeck {
            guard connection === client, !Task.isCancelled else { return }
            // The HTTP session is valid even when the virtual device is disabled.
            clearKeys()
            let text = "Connected to Stream Deck 8 · MCP Deck is off."
            if status != text { status = text }
        } catch {
            guard connection === client, !Task.isCancelled else { return }
            client.close()
            connection = nil
            clearKeys()
            let text = "Can’t reach the Stream Deck 8 HTTP server."
            if status != text { status = text }
        }
    }

    nonisolated static func deviceSuffix(_ clientID: String) -> String {
        // Match Android's UUID.nameUUIDFromBytes prefix. This is only the keypad name.
        Insecure.MD5.hash(data: Data(clientID.utf8)).prefix(5).map { String(format: "%02X", $0) }.joined()
    }

    func artwork(suffix: String, product: String, rows: Int, slots: Int, samples: Data?) async -> [StreamDeckArtwork] {
        guard enabled, let client = connection, (1...0x7fff).contains(slots), !RemoteUnlockManager.shared.isLocked else { return [] }
        guard let panel = try? await client.visiblePanel(ending: "[4057/\(product)\(suffix)]"),
              connection === client, !Task.isCancelled else { return [] }
        let root = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/com.elgato.StreamDeck/ProfilesV3")
        return await Task.detached(priority: .userInitiated) {
            panel.artwork(root: root, rows: rows, slots: slots, samples: samples)
        }.value
    }

    func press(_ key: UUID) async throws {
        guard enabled, !RemoteUnlockManager.shared.isLocked, let client = connection,
              let id = targets[key] else { throw DeckError("Stream Deck key unavailable.") }
        // Never replay a tap after a timeout. The action might already have run.
        try await client.press(id)
    }
}

@MainActor
private final class StreamDeckConnection {
    struct NoDeck: Error {}
    private static let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)
    private let endpoint: URL
    private let version = "2025-06-18"
    private var sessionID: String?
    private var generation: String?
    private var panelDevice: String?
    private let invalid = DeckError("Stream Deck did not accept the request.")

    init(endpoint: URL) { self.endpoint = endpoint }

    func close() {
        guard let sessionID else { return }
        var request = URLRequest(url: endpoint, timeoutInterval: 2)
        request.httpMethod = "DELETE"
        request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id")
        request.setValue(version, forHTTPHeaderField: "MCP-Protocol-Version")
        Self.session.dataTask(with: request).resume()
    }

    func actions() async throws -> [(id: String, title: String)] {
        if generation == nil {
            let info = try await request("initialize", [
                "protocolVersion": version, "capabilities": [:] as [String: String],
                "clientInfo": ["name": "MacDeck", "version": AppUpdates.version]
            ])
            guard let server = info["serverInfo"] as? [String: Any],
                  server["name"] as? String == "Elgato Stream Deck", sessionID != nil else { throw invalid }
            _ = try await request("notifications/initialized", [:])
            let start = try await tool("generation_start", ["task_description": "Show and press MCP Deck keys"])
            guard let token = start["generation_id"] as? String, !token.isEmpty else { throw invalid }
            generation = token
        }
        let result = try await tool("action_list_executable", [:])
        guard let items = result["actions"] as? [[String: Any]], items.count <= 32 else { throw invalid }
        var seen = Set<String>()
        return try items.filter {
            $0["controller"] as? String == "Keypad" && $0["plugin_missing"] as? Bool != true
        }.sorted {
            (($0["row"] as? Int ?? 0), ($0["col"] as? Int ?? 0)) <
            (($1["row"] as? Int ?? 0), ($1["col"] as? Int ?? 0))
        }.map { item in
            guard let id = item["id"] as? String, (1...256).contains(id.utf8.count),
                  seen.insert(id).inserted else { throw invalid }
            let states = item["states"] as? [[String: Any]]
            let active = states?.first { $0["index"] as? Int == item["current_state"] as? Int }
            let title = [active?["title"], item["title"], item["type_name"]].compactMap { $0 as? String }
                .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }.first { !$0.isEmpty }
            return (id, String((title ?? "Action").prefix(48)))
        }
    }

    func visiblePanel(ending: String) async throws -> StreamDeckPanel? {
        guard generation != nil else { return nil }
        if panelDevice?.hasSuffix(ending) != true {
            let result = try await tool("device_list", [:])
            let devices = result["devices"] as? [[String: Any]]
            panelDevice = devices?.compactMap { $0["id"] as? String }.first { $0.hasSuffix(ending) }
        }
        guard let device = panelDevice else { return nil }
        guard let layer = try? await tool("layer_get_visible", ["device_id": device]),
              let id = layer["id"] as? String, let layerID = UUID(uuidString: id),
              let keys = layer["actions"] as? [[String: Any]], keys.count <= 32 else {
            panelDevice = nil
            return nil
        }
        let actions: [StreamDeckPanel.Key] = keys.compactMap {
            guard $0["controller"] as? String == "Keypad", $0["plugin_missing"] as? Bool != true,
                  let value = $0["id"] as? String, let action = UUID(uuidString: value),
                  let column = $0["col"] as? Int, let row = $0["row"] as? Int,
                  let state = $0["current_state"] as? Int else { return nil }
            return .init(id: action, column: column, row: row, state: state, liveTitle: $0["title"] as? String)
        }
        return StreamDeckPanel(device: device, id: layerID, keys: actions)
    }

    func press(_ id: String) async throws {
        guard generation != nil else { throw invalid }
        let result = try await tool("action_execute", ["id": id])
        if let status = result["status"] as? String, status != "ok" { throw invalid }
    }

    private func tool(_ name: String, _ arguments: [String: String]) async throws -> [String: Any] {
        var args = arguments
        args["generation_id"] = generation
        let response = try await request("tools/call", ["name": name, "arguments": args])
        let text = (response["content"] as? [[String: Any]])?.first?["text"] as? String
        if response["isError"] as? Bool == true {
            if name == "action_list_executable", text == "No AI device found" { throw NoDeck() }
            throw invalid
        }
        if let fields = response["structuredContent"] as? [String: Any] { return fields }
        if let text, let fields = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] { return fields }
        throw invalid
    }

    private func request(_ method: String, _ params: [String: Any]) async throws -> [String: Any] {
        let notification = method == "notifications/initialized"
        let id = UUID().uuidString
        var body: [String: Any] = ["jsonrpc": "2.0", "method": method, "params": params]
        if !notification { body["id"] = id }
        var request = URLRequest(url: endpoint, timeoutInterval: 4)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        if let sessionID {
            request.setValue(sessionID, forHTTPHeaderField: "Mcp-Session-Id")
            request.setValue(version, forHTTPHeaderField: "MCP-Protocol-Version")
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (bytes, response) = try await Self.session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              http.expectedContentLength <= 524288 else { throw invalid }
        if notification { return [:] }
        if method == "initialize" { sessionID = http.value(forHTTPHeaderField: "Mcp-Session-Id") }
        let stream = http.mimeType == "text/event-stream"
        var data = Data()
        var count = 0
        for try await byte in bytes {
            count += 1
            guard count <= 524288 else { throw invalid }
            if stream && byte == 10 {
                defer { data.removeAll(keepingCapacity: true) }
                guard data.starts(with: "data:".utf8) else { continue }
                if let output = try result(data.dropFirst(5), id: id) { return output }
            } else { data.append(byte) }
        }
        guard let output = try result(data, id: id) else { throw invalid }
        return output
    }

    private func result(_ data: Data, id: String) throws -> [String: Any]? {
        guard let message = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              message["id"] as? String == id else { return nil }
        guard let value = message["result"] as? [String: Any] else { throw invalid }
        return value
    }
}
