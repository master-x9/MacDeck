import Foundation

extension DeckPage {
    // The two-row wire format keeps ten slots. Neo presents slots 9 and 10 on a second screen.
    func hasKeys(rows: Int) -> Bool {
        tiles.prefix(rows * 5).contains { $0 != nil }
    }

    func key(at slot: Int, matching tileID: UUID?) -> DeckTile? {
        guard tiles.indices.contains(slot), let key = tiles[slot],
              tileID == nil || tileID == key.id else { return nil }
        return key
    }

    // A new live icon or status shouldn't invalidate an in-flight tap on the same action.
    func retainingKeyIDs(from previous: DeckPage?) -> DeckPage {
        guard let previous, previous.id == id else { return self }
        var page = self
        for slot in tiles.indices where previous.tiles.indices.contains(slot) {
            guard let old = previous.tiles[slot], let current = tiles[slot],
                  old.tileType == current.tileType, old.bindings == current.bindings, old.label == current.label else { continue }
            page.tiles[slot]?.id = old.id
        }
        return page
    }

    // The phone only needs the key face and its identity. Workflows stay on the host.
    func phonePage(rows: Int, active: (DeckTile) -> Bool, display: (DeckTile) -> DeckTile = { $0 }) -> DeckPage {
        var page = self
        page.triggerBundleIDs = []
        page.tiles = tiles.prefix(rows * 5).map { original in
            guard let original else { return nil }
            var key = display(original)
            key.isActive = active(key) ? true : nil
            key.customLabel = key.label
            key.gestureLabels = key.bindings?.mapValues(\.label)
            key.bindings = nil
            if key.isTrackpad { key.control = "trackpad" }
            switch key.tileType {
            case .systemControl(let action):
                if key.hasCustomIcon != true {
                    key.hasCustomIcon = false
                    key.iconData = action.phoneGlyph ?? key.iconData
                }
            case .obsControl, .discordControl, .multiAction, .pageLink, .tool:
                key.tileType = .shortcut(name: key.label)
            default: break
            }
            return key
        }
        return page
    }

    func reusingArtwork(from previous: DeckPage?) -> DeckPage {
        guard let previous, previous.id == id else { return self }
        var update = self
        for i in tiles.indices where previous.tiles.indices.contains(i) {
            guard let icon = tiles[i]?.iconData, icon == previous.tiles[i]?.iconData else { continue }
            update.tiles[i]?.iconData = nil
            update.tiles[i]?.reuseIcon = true
        }
        return update
    }
}

extension DeckStep {
    @MainActor
    @discardableResult
    static func run(_ steps: [DeckStep], minimum: Int = 2, execute: (TileType) async -> Bool) async -> Bool {
        guard valid(steps, minimum: minimum) else { return false }
        for step in steps {
            if step.delayMs > 0 {
                do { try await Task.sleep(for: .milliseconds(step.delayMs)) }
                catch { return false }
            }
            guard !Task.isCancelled, await execute(step.action) else { return false }
        }
        return !Task.isCancelled
    }
}

extension ServerMessage {
    static func pageUpdate(_ pages: [DeckPage], previous: [DeckPage], reuseIcons: Bool, partial: Bool) -> Self {
        guard !previous.isEmpty else { return .pageSync(pages) }
        // A PAGE_VISIBLE acknowledgement also opts into merging changed pages by ID.
        let patch = partial && pages.map(\.id) == previous.map(\.id)
        let prior = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let changed = patch ? pages.filter { $0 != prior[$0.id] } : pages
        let output = reuseIcons ? changed.map { $0.reusingArtwork(from: prior[$0.id]) } : changed
        return .pageSync(output, partial: patch)
    }
}
