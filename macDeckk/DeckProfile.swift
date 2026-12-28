import SwiftUI
import UniformTypeIdentifiers
import ImageIO

// Only saved pages belong in a profile. Pairing data and integration settings are separate.
nonisolated struct DeckProfile: Codable, Sendable {
    var version = 1
    var platform = "macOS"
    var pages: [DeckPage]
    static let maxBytes = 64 * 1024 * 1024

    func encoded() throws -> Data {
        let data = try JSONEncoder().encode(self)
        guard data.count <= Self.maxBytes else { throw DeckError("Reduce artwork to keep the profile below 64 MB.") }
        return data
    }

    static func read(_ url: URL) throws -> [DeckPage] {
        guard try url.resourceValues(forKeys: [.fileSizeKey]).fileSize.map({ $0 <= maxBytes }) == true else {
            throw DeckError("Choose a MacDeck profile up to 64 MB.")
        }
        return try decode(Data(contentsOf: url, options: .mappedIfSafe))
    }

    static func decode(_ data: Data) throws -> [DeckPage] {
        guard data.count <= maxBytes, let profile = try? JSONDecoder().decode(Self.self, from: data),
              profile.platform == "macOS", profile.version == 1, (1...256).contains(profile.pages.count),
              Set(profile.pages.map(\.id)).count == profile.pages.count else {
            throw DeckError("Choose a valid MacDeck profile for macOS.")
        }
        let references = Dictionary(uniqueKeysWithValues: profile.pages.map { ($0.id, (UUID(), $0.name)) })
        return try profile.pages.map { page in
            guard page.pageNumber > 0, page.tiles.count == DeckPage.slotCount, !page.name.isEmpty,
                  page.name.count <= 256, page.triggerBundleIDs.count <= 256,
                  page.triggerBundleIDs.allSatisfy({ !$0.isEmpty && $0.count <= 255 }) else {
                throw DeckError("Invalid page in profile.")
            }
            var result = page
            result.id = references[page.id]!.0
            for index in page.tiles.indices {
                guard var key = page.tiles[index] else { continue }
                guard key.slotIndex == index, key.tileType.validForImport, key.validOptions,
                      key.bindings?.values.allSatisfy({ $0.action.validForImport }) != false, (key.customLabel?.count ?? 0) <= 256,
                      key.iconData.map(validImage) != false else {
                    throw DeckError("Check key \(index + 1) on “\(page.name)”. Nothing was imported.")
                }
                if case .pageLink(let old, _) = key.tileType {
                    guard old != page.id, let (id, name) = references[old] else {
                        throw DeckError("A page link has no destination in the profile.")
                    }
                    key.tileType = .pageLink(pageID: id, name: name)
                }
                key.id = UUID()
                key.clearDisplayState()
                result.tiles[index] = key
            }
            return result
        }
    }

    static func validImage(_ data: Data) -> Bool {
        guard data.count <= 1024 * 1024, let image = CGImageSourceCreateWithData(data as CFData, nil),
              let attrs = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
              let width = attrs[kCGImagePropertyPixelWidth] as? Int,
              let height = attrs[kCGImagePropertyPixelHeight] as? Int else { return false }
        return (1...4096).contains(width) && (1...4096).contains(height) &&
            width * height * CGImageSourceGetCount(image) <= 64_000_000
    }
}

extension TileType {
    nonisolated var validForImport: Bool {
        guard isValid else { return false }
        switch self {
        case .multiAction(let steps, let alternate):
            return (steps + (alternate?.steps ?? [])).allSatisfy { $0.action.validForImport && $0.label.count <= 256 }
        case .website(let value, _):
            let address = value.contains("://") ? value : "https://" + value
            guard let url = URL(string: address) else { return false }
            return ["https", "http"].contains(url.scheme?.lowercased()) && url.host?.isEmpty == false
        case .app(let bundle, _): return !bundle.isEmpty && bundle.count <= 255
        case .shortcut(let name) where name.hasPrefix("MACRO|"): return Self.macro(name) != nil
        case .shortcut(let name): return !name.isEmpty && !name.hasPrefix("-") && name.count <= 512
        default: return true
        }
    }
}

struct ProfileMenu: View {
    @EnvironmentObject private var store: PageStore
    @State private var busy = false

    var body: some View {
        Menu {
            Button("Export Profile…", systemImage: "square.and.arrow.up", action: exportProfile)
            Button("Import Profile…", systemImage: "square.and.arrow.down", action: importProfile)
        } label: {
            Label("Profiles", systemImage: "ellipsis.circle")
        }.labelStyle(.iconOnly).menuStyle(.borderlessButton).fixedSize()
            .disabled(busy).help("Back up or import a profile")
    }

    private func exportProfile() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "MacDeck Profile.json"
        panel.message = "Includes all saved pages, snippets, local paths and artwork. Keep this backup private."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let profile = DeckProfile(pages: store.pages)
        busy = true
        Task {
            defer { busy = false }
            do {
                try await Task.detached(priority: .utility) {
                    try profile.encoded().write(to: url, options: .atomic)
                }.value
            } catch { NSAlert(error: error).runModal() }
        }
    }

    private func importProfile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.message = "Add pages from a trusted MacDeck backup."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let imported = try await Task.detached(priority: .utility) { try DeckProfile.read(url) }.value
                let alert = NSAlert()
                alert.messageText = "Add \(imported.count) pages?"
                alert.informativeText = "Your existing pages stay in place. Keys can run shortcuts and control apps. Import only files you trust.\n\n" +
                    imported.prefix(10).map(\.name).joined(separator: " · ")
                alert.addButton(withTitle: "Import")
                alert.addButton(withTitle: "Cancel")
                guard alert.runModal() == .alertFirstButtonReturn else { return }
                try await store.addImportedPages(imported)
            } catch { NSAlert(error: error).runModal() }
        }
    }
}
