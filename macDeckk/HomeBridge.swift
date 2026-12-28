import Foundation
import Security
import SwiftUI

nonisolated final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

nonisolated struct HomeServer: Codable, Sendable, Equatable {
    let url: URL
    let token: String

    init(address: String, token: String) throws {
        guard let url = URL(string: address), let host = url.host?.lowercased(), !host.isEmpty,
              ["", "/"].contains(url.path), url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil, (1...65535).contains(url.port ?? 80),
              url.scheme == "https" || (url.scheme == "http" && Self.local(host)),
              (1...8192).contains(token.utf8.count), token.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw DeckError("Enter the Home Assistant server URL and access token. Use HTTPS outside your local network.")
        }
        self.url = url
        self.token = token
    }

    private static func local(_ host: String) -> Bool {
        if ["localhost", "[::1]", "::1"].contains(host) || host.hasSuffix(".local") { return true }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        let ip = octets.compactMap { UInt8($0) }
        guard octets.count == 4, ip.count == 4 else { return false }
        return ip[0] == 127 || ip[0] == 10 || (ip[0] == 172 && (16...31).contains(ip[1])) ||
            (ip[0] == 192 && ip[1] == 168)
    }

    static func valid(_ entity: String, service: String) -> Bool {
        guard entity.utf8.count <= 255, entity.range(of: #"^(light|switch|fan|scene|input_boolean)\.[a-z0-9_]+\z"#,
            options: .regularExpression) != nil else { return false }
        return entity.hasPrefix("scene.") ? service == "turn_on" : ["toggle", "turn_on", "turn_off"].contains(service)
    }

    private static let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)

    private func call(_ path: String, entity: String? = nil) async throws -> Data {
        var request = URLRequest(url: url.appendingPathComponent("api/" + path),
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 4)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        if let entity {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(["entity_id": entity])
        }
        let (bytes, response) = try await Self.session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw DeckError("Home Assistant rejected the request. Check the server, token and entity ID.")
        }
        let tooLarge = DeckError("Unexpected response size from Home Assistant.")
        guard response.expectedContentLength <= 2_000_000 else { throw tooLarge }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 2_000_000 else { throw tooLarge }
            data.append(byte)
        }
        return data
    }

    func verify() async throws {
        let data = try await call("")
        guard (try? JSONDecoder().decode([String: String].self, from: data))?["message"] == "API running." else {
            throw DeckError("This server didn’t respond as Home Assistant.")
        }
    }

    func perform(_ tool: DeckTool) async throws {
        guard tool.kind == .home, tool.isValid, let domain = tool.target.split(separator: ".").first else {
            throw DeckError("Check the entity ID and service.")
        }
        _ = try await call("services/\(domain)/\(tool.option)", entity: tool.target)
    }

    func states(_ entities: Set<String>) async -> [String: KeyState] {
        await withTaskGroup(of: (String, KeyState).self) { group in
            var values: [String: KeyState] = [:]
            for (index, entity) in entities.enumerated() {
                if index >= 4, let (id, value) = await group.next() { values[id] = value }
                if Task.isCancelled { break }
                group.addTask {
                    let value = try? await state(entity)
                    return (entity, value ?? KeyState(detail: "Unavailable"))
                }
            }
            for await (entity, value) in group { values[entity] = value }
            return values
        }
    }

    func state(_ entity: String) async throws -> KeyState {
        struct Result: Decodable { let state: String }
        guard Self.valid(entity, service: "turn_on") else { throw DeckError("Invalid entity.") }
        let data = try await call("states/\(entity)")
        let state = try JSONDecoder().decode(Result.self, from: data).state
        return KeyState(detail: entity.hasPrefix("scene.") ? "Activate" : String(state.capitalized.prefix(24)), active: state == "on")
    }
}

actor HomeBridge {
    static let shared = HomeBridge()
    private let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "com.macdeck.homeassistant",
        kSecAttrAccount as String: NSUserName()
    ]
    private var cached: HomeServer?

    func current() -> HomeServer? {
        if let cached { return cached }
        var search = query
        search[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(search as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        cached = try? JSONDecoder().decode(HomeServer.self, from: data)
        return cached
    }

    func configure(_ server: HomeServer?) async throws {
        if let server {
            try await server.verify()
            let values = [kSecValueData as String: try JSONEncoder().encode(server)]
            var status = SecItemUpdate(query as CFDictionary, values as CFDictionary)
            if status == errSecItemNotFound {
                status = SecItemAdd(query.merging(values) { _, value in value } as CFDictionary, nil)
            }
            guard status == errSecSuccess else { throw DeckError("Couldn’t save the token in Keychain.") }
        } else {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw DeckError("Couldn’t remove the token.") }
        }
        cached = server
    }

    func perform(_ tool: DeckTool) async throws {
        guard let server = current() else { throw DeckError("Connect Home Assistant in the key editor.") }
        try await server.perform(tool)
    }

    func states(_ entities: Set<String>) async -> [String: KeyState] {
        guard let server = current() else { return [:] }
        let results = await server.states(entities)
        return cached == server ? results : [:]
    }
}

struct HomeFields: View {
    @Binding var tool: DeckTool
    @State private var address = ""
    @State private var token = ""
    @State private var message = ""
    @State private var connected = false
    @State private var checking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Entity ID, e.g. light.desk", text: $tool.target)
            Picker("On press", selection: $tool.option) {
                Text("Toggle").tag("toggle")
                Text("On / activate").tag("turn_on")
                Text("Off").tag("turn_off")
            }.pickerStyle(.segmented)
                .disabled(tool.target.hasPrefix("scene."))
                .onChange(of: tool.target) { if tool.target.hasPrefix("scene.") { tool.option = "turn_on" } }
            Text("Supports lights, switches, fans, input booleans and scenes.").foregroundStyle(.secondary)
            Divider()
            Text("Home Assistant connection · all keys").font(.headline)
            TextField("Server URL", text: $address)
            SecureField("Long-lived access token", text: $token)
            if address.hasPrefix("http://") { Text("HTTP sends your token unencrypted. Use HTTPS when available.").foregroundStyle(.orange) }
            HStack {
                Button("Test & Save") { configure(remove: false) }.disabled(token.isEmpty || checking)
                if connected { Button("Disconnect") { configure(remove: true) }.disabled(checking) }
                if checking { ProgressView().controlSize(.small) }
            }
            Text(message).font(.callout).foregroundStyle(.secondary)
        }
        .textFieldStyle(.roundedBorder)
        .task {
            if let url = await HomeBridge.shared.current()?.url, address.isEmpty {
                address = url.absoluteString
                connected = true
                message = "Connection saved in Keychain."
            }
        }
    }

    private func configure(remove: Bool) {
        checking = true
        Task {
            defer { checking = false }
            do {
                let server = remove ? nil : try HomeServer(address: address, token: token)
                try await HomeBridge.shared.configure(server)
                token = ""
                connected = !remove
                message = remove ? "Connection removed." : "Connected. Token saved in Keychain."
            } catch { message = error.localizedDescription }
        }
    }
}
