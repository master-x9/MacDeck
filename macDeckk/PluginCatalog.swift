import SwiftUI
import UniformTypeIdentifiers

nonisolated struct DeckPlugin: Codable, Sendable {
    struct Key: Codable, Sendable {
        var title: String
        var kind: String
        var value: String
        var color: String

        static func shortcut(_ name: String) -> (action: TileType, symbol: String)? {
            let shortcuts = [
                "Undo": (6, "arrow.uturn.backward"), "Redo": (6, "arrow.uturn.forward"),
                "Find": (3, "magnifyingglass"), "Select all": (0, "selection.pin.in.out"),
                "Save": (1, "square.and.arrow.down"), "Copy": (8, "doc.on.doc"),
                "Paste": (9, "doc.on.clipboard"), "Bold": (11, "bold"),
                "Italic": (34, "italic"), "Underline": (32, "underline")
            ]
            guard let (code, symbol) = shortcuts[name] else { return nil }
            let flags: CGEventFlags = name == "Redo" ? [.maskCommand, .maskShift] : .maskCommand
            return (.shortcut(name: "MACRO|\(code)|\(flags.rawValue)"), symbol)
        }

        func action() -> TileType? {
            switch kind {
            case "shortcut": return Self.shortcut(value)?.action
            case "website":
                guard value.hasPrefix("https://"), let url = URL(string: value), url.host?.isEmpty == false,
                      url.user == nil, url.password == nil else { return nil }
                return .website(url: value, name: title)
            case "system":
                guard let action = SystemControlAction(rawValue: value),
                      [.previousTrack, .playPause, .nextTrack, .mute, .volumeDown, .volumeUp,
                       .brightnessDown, .brightnessUp, .keepAwake, .missionControl, .desktop].contains(action) else { return nil }
                return .systemControl(action: action)
            case "widget": return .tool(DeckTool(kind: .widget, target: value, option: "readout"))
            case "window": return .tool(DeckTool(kind: .window, target: "front", option: value))
            case "spotify": return .tool(DeckTool(kind: .spotify, target: "spotify", option: value))
            case "volume": return .tool(DeckTool(kind: .volume, target: "system", option: value))
            default: return nil
            }
        }
    }

    var version: Int
    var name: String
    var description: String
    var keys: [Key]

    func page() throws -> DeckPage {
        guard version == 1, (1...64).contains(name.count), !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              (1...200).contains(description.count), (1...20).contains(keys.count) else {
            throw DeckError("Choose a version 1 MacDeck plugin with 1–20 keys.")
        }
        var page = DeckPage(name: name, pageNumber: 1)
        for (slot, key) in keys.enumerated() {
            guard ["graphite", "blue", "teal", "amber", "violet", "red"].contains(key.color),
                  (1...48).contains(key.title.count), !key.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  key.value.count <= 2048, !key.value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
                  let type = key.action(), type.isValid else { throw DeckError("Invalid plugin key \(slot + 1).") }
            page.tiles[slot] = DeckTile(slotIndex: slot, tileType: type, customLabel: key.title,
                                        keyColor: key.color == "graphite" ? nil : key.color)
        }
        return page
    }

    static func catalog() throws -> [Self] {
        guard let path = Bundle.main.url(forResource: "DeckCatalog", withExtension: "json") else {
            throw DeckError("The built-in catalog is missing. Reinstall MacDeck.")
        }
        let packs = try JSONDecoder().decode([Self].self, from: Data(contentsOf: path))
        for pack in packs { _ = try pack.page() }
        return packs
    }

    static func read(_ data: Data) throws -> Self {
        guard data.count <= 65_536, let raw = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(raw.keys) == ["name", "description", "version", "keys"], let keys = raw["keys"] as? [[String: Any]],
              keys.allSatisfy({ Set($0.keys) == ["title", "color", "kind", "value"] }) else {
            throw DeckError("Invalid MacDeck plugin manifest.")
        }
        let pack = try JSONDecoder().decode(Self.self, from: data)
        _ = try pack.page()
        return pack
    }
}

struct Marketplace: View {
    @EnvironmentObject private var store: PageStore
    @Environment(\.dismiss) private var dismiss
    @State private var packs: [DeckPlugin] = []
    @State private var preview: DeckPlugin?
    @State private var installing = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                if preview != nil {
                    Button("Back", systemImage: "chevron.left") { preview = nil; error = nil }
                        .labelStyle(.iconOnly)
                }
                Text(preview?.name ?? "Marketplace").font(.title2.bold()).lineLimit(1)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text(preview?.description ?? "Install a local pack as a new page. You can edit or remove every key.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if let preview {
                        ForEach(preview.keys.indices, id: \.self) { slot in
                            let key = preview.keys[slot]
                            HStack {
                                Image(systemName: key.action()?.systemImageName ?? "square").frame(width: 34)
                                Text(key.title).fontWeight(.medium)
                                Spacer()
                                Text(key.value).lineLimit(2).foregroundStyle(.secondary).textSelection(.enabled)
                            }.padding(10).background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10))
                        }
                    } else {
                        ForEach(packs, id: \.name) { pack in
                            Button {
                                preview = pack
                                error = nil
                            } label: {
                                HStack(spacing: 14) {
                                    Image(systemName: pack.keys.first?.action()?.systemImageName ?? "square.grid.2x2")
                                        .font(.system(size: 21)).foregroundStyle(.mint)
                                        .frame(width: 44, height: 44)
                                        .background(.mint.opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(pack.name).font(.headline)
                                        Text(pack.description).foregroundStyle(.secondary).font(.callout)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                    Spacer()
                                    Text("\(pack.keys.count) keys").foregroundStyle(.secondary)
                                    Image(systemName: "chevron.right").font(.caption)
                                }.padding(10).background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 12))
                            }.buttonStyle(.plain)
                        }
                    }
                }.padding(2)
            }
            if let error { Text(error).foregroundStyle(.orange).lineLimit(3) }
            HStack {
                Button("Import Plugin…", systemImage: "square.and.arrow.down", action: open)
                Spacer()
                if let preview {
                    Button("Install Page") {
                        installing = true
                        Task {
                            defer { installing = false }
                            do {
                                try await store.installPlugin(preview)
                                dismiss()
                            } catch { self.error = error.localizedDescription }
                        }
                    }.buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(20).frame(width: 530, height: 510).background(Color(white: 0.12))
        .disabled(installing).interactiveDismissDisabled(installing)
        .onAppear {
            do { packs = try DeckPlugin.catalog() }
            catch { self.error = error.localizedDescription }
        }
    }

    private func open() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            guard try url.resourceValues(forKeys: [.fileSizeKey]).fileSize.map({ $0 <= 65_536 }) == true else {
                throw DeckError("Choose a MacDeck plugin up to 64 KB.")
            }
            preview = try DeckPlugin.read(Data(contentsOf: url))
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}
