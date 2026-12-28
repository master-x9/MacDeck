import SwiftUI

nonisolated struct KeyInput: Codable, Sendable {
    let kind: String
    var dx = 0
    var dy = 0

    static let gestures = ["hold", "double", "left", "right", "up", "down"]
    static func title(_ kind: String) -> String {
        switch kind {
        case "hold": "Long press"
        case "double": "Double tap"
        default: "Swipe " + kind
        }
    }

    var validPointer: Bool {
        switch kind {
        case "move", "scroll": (-512...512).contains(dx) && (-512...512).contains(dy)
        case "click", "rightClick", "doubleClick", "nextApp", "previousApp": dx == 0 && dy == 0
        default: false
        }
    }
}

nonisolated extension DeckTile {
    var isTrackpad: Bool {
        if case .tool(let tool) = tileType { return tool.kind == .trackpad && tool.isValid }
        return false
    }

    var allowedGestures: [String] {
        if case .tool(let tool) = tileType, tool.acceptsLevel { return ["hold", "double", "left", "right"] }
        return KeyInput.gestures
    }

    mutating func retainOptions(from original: DeckTile?) {
        guard let original else { return }
        span = original.span
        switch (original.tileType, tileType) {
        case (.multiAction, .multiAction): break
        case let (.tool(old), .tool(new)) where old.kind == new.kind: break
        default: return
        }
        bindings = original.bindings
        if original.hasCustomIcon == true {
            hasCustomIcon = true
            iconData = original.iconData
        }
    }

    var validOptions: Bool {
        guard span == nil || ["wide", "tall", "large"].contains(span) else { return false }
        return bindings?.allSatisfy { kind, step in
            allowedGestures.contains(kind) && step.isValid && step.delayMs == 0 &&
                !step.label.isEmpty && step.label.count <= 256
        } ?? true
    }
}

nonisolated extension DeckPage {
    static func columns(rows: Int) -> Int { rows == 2 ? 4 : 5 }

    struct Cell: Identifiable {
        let id: Int
        let width: Int
        let height: Int
    }

    // Enlarge only over unused cells. Rotating the phone must never hide another key.
    func cells(rows: Int) -> [Cell] {
        let columns = Self.columns(rows: rows)
        let count = min(tiles.count, rows * columns)
        var occupied = Set<Int>()
        var result: [Cell] = []
        for slot in 0..<count where !occupied.contains(slot) {
            let span = tiles[slot]?.span
            let wide = span == "wide" || span == "large"
            let tall = span == "tall" || span == "large"
            let extra = (wide ? [slot + 1] : []) + (tall ? [slot + columns] : []) + (wide && tall ? [slot + columns + 1] : [])
            let fits = (!wide || slot % columns < columns - 1) && extra.allSatisfy { $0 < count && tiles[$0] == nil && !occupied.contains($0) }
            if fits { occupied.formUnion(extra) }
            result.append(Cell(id: slot, width: wide && fits ? 2 : 1, height: tall && fits ? 2 : 1))
        }
        return result
    }

    func firstOpenSlot(rows: Int) -> Int? { cells(rows: rows).first { tiles[$0.id] == nil }?.id }
}

struct KeyOptions: View {
    @EnvironmentObject private var store: PageStore
    @Environment(\.dismiss) private var dismiss
    let pageID: UUID
    let original: DeckTile
    @State private var key: DeckTile

    init(pageID: UUID, key: DeckTile) {
        self.pageID = pageID
        original = key
        _key = State(initialValue: key)
    }

    private var fits: Bool {
        guard var page = store.activePage else { return false }
        page.tiles[key.slotIndex] = key
        guard let cell = page.cells(rows: store.gridRows).first(where: { $0.id == key.slotIndex }) else { return false }
        return key.span == nil || cell.width * cell.height > 1
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(key.label, systemImage: key.tileType.systemImageName).font(.title2.bold()).lineLimit(1)
            Picker("Key size", selection: $key.span) {
                Text("1 × 1").tag(nil as String?)
                Text("2 × 1").tag("wide" as String?)
                Text("1 × 2").tag("tall" as String?)
                Text("2 × 2").tag("large" as String?)
            }.pickerStyle(.segmented)
            Text(fits ? "Keys expand right and down when the adjacent spaces are free." : "No room here. The key will stay 1 × 1 until there is space.")
                .foregroundStyle(fits ? Color.secondary : .orange)
            Divider()
            Text("Phone gestures").font(.headline)
            ForEach(key.allowedGestures, id: \.self) { kind in
                LabeledContent(KeyInput.title(kind)) {
                    Menu(key.bindings?[kind]?.label ?? "Unassigned") {
                        Button("Unassigned") { key.bindings?[kind] = nil }
                        Divider()
                        Button("Next app") { bind(kind, .tool(DeckTool(kind: .switchApp, target: "front", option: "next")), "Next app") }
                        Button("Previous app") { bind(kind, .tool(DeckTool(kind: .switchApp, target: "front", option: "previous")), "Previous app") }
                        Menu("System") {
                            ForEach(SystemControlAction.allCases.filter { TileType.systemControl(action: $0).canSequence }, id: \.self) { action in
                                Button(action.displayName) { bind(kind, .systemControl(action: action), action.displayName) }
                            }
                        }
                        ForEach(store.pages) { page in
                            let available = page.tiles.compactMap { $0 }.filter { $0.tileType.canSequence }
                            if !available.isEmpty {
                                Menu(page.name) {
                                    ForEach(available) { tile in
                                        Button("\(tile.slotIndex + 1) · \(tile.label)") { bind(kind, tile.tileType, tile.label) }
                                    }
                                }
                            }
                        }
                    }.frame(width: 245)
                }
            }
            Text("Gestures copy one action. Swipes assigned here take priority over page navigation. Dials and sliders use vertical drags for volume.")
                .foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save Key") {
                    guard store.selectedPageID == pageID,
                          store.activePage?.key(at: key.slotIndex, matching: original.id) != nil else { return }
                    if key.bindings?.isEmpty == true { key.bindings = nil }
                    if key.bindings != original.bindings { key.id = UUID() }
                    store.assignTile(key, toSlot: key.slotIndex)
                    dismiss()
                }.disabled(!key.validOptions).keyboardShortcut(.defaultAction)
            }
        }.padding(22).frame(width: 455).fixedSize(horizontal: false, vertical: true)
            .background(Color(white: 0.12))
    }

    private func bind(_ kind: String, _ type: TileType, _ label: String) {
        if key.bindings == nil { key.bindings = [:] }
        key.bindings?[kind] = DeckStep(action: type, label: String(label.prefix(256)), delayMs: 0)
    }
}
