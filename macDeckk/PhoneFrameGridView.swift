import SwiftUI
import AppKit
import UniformTypeIdentifiers

extension DragTilePayload {
    var itemProvider: NSItemProvider {
        let provider = NSItemProvider()
        provider.registerDataRepresentation(for: .data, visibility: .ownProcess) { complete in
            do { complete(try JSONEncoder().encode(self), nil) }
            catch { complete(nil, error) }
            return nil
        }
        return provider
    }
}

enum TileImageCache {
    private static let cache: NSCache<NSData, NSImage> = {
        let cache = NSCache<NSData, NSImage>()
        cache.countLimit = 160
        return cache
    }()

    static func image(for data: Data) -> NSImage? {
        let key = data as NSData
        if let cached = cache.object(forKey: key) { return cached }
        guard let image = NSImage(data: data) else { return nil }
        cache.setObject(image, forKey: key)
        return image
    }
}

private let keyColors: [String: Color] = [
    "blue": .blue, "teal": .teal, "violet": .purple, "amber": .orange, "red": .red
]
private let selectionRing = Color.accentColor

extension SystemControlAction {
    var keySymbol: String {
        switch self {
        case .brightnessUp, .brightnessDown, .playPause, .previousTrack, .nextTrack, .volumeUp,
             .volumeDown, .mute, .keepAwake, .emptyTrash, .sleepMac:
            defaultSystemImageName + ".fill"
        default: defaultSystemImageName
        }
    }
}

struct KeyEditorRequest: Identifiable {
    let id = UUID()
    let slot: Int
    let kind: DeckTool.Kind?
}

struct PhoneFrameGridView: View {
    @EnvironmentObject var store: PageStore
    @EnvironmentObject var network: DeckNetworkManager
    @Binding var selectedSlot: Int?
    let runMode: Bool

    @State private var inspecting: Int?
    @Binding var editor: KeyEditorRequest?
    @State private var options: DeckTile?
    @State private var folderSlot: Int?
    @State private var folderName = ""
    @State private var copiedKey: DeckTile?

    var body: some View {
        if let page = store.activePage {
            let editable = !runMode && store.activePageIndex != nil
            let rows = store.gridRows
            let columns = DeckPage.columns
            let target = selectedSlot ?? page.firstOpenSlot(rows: rows)
            VStack(spacing: 10) {
                GeometryReader { geometry in
                    let gap = rows == 4 ? 8.0 : 11.0
                    let width = max(1, (geometry.size.width - 80 - CGFloat(columns - 1) * gap) / CGFloat(columns))
                    let height = max(1, (geometry.size.height - 32 - CGFloat(rows - 1) * gap) / CGFloat(rows))
                    let size = min(width, height)
                    ZStack(alignment: .topLeading) {
                        ForEach(page.cells(rows: rows)) { cell in
                            gridKey(page: page, slot: cell.id, size: size, editable: editable, target: target,
                                    width: CGFloat(cell.width) * (width + gap) - gap,
                                    height: CGFloat(cell.height) * (height + gap) - gap)
                                .offset(x: CGFloat(cell.id % columns) * (width + gap), y: CGFloat(cell.id / columns) * (height + gap))
                        }
                    }
                    .frame(width: CGFloat(columns) * (width + gap) - gap, height: CGFloat(rows) * (height + gap) - gap, alignment: .topLeading)
                    .padding(.horizontal, 40)
                    .padding(.vertical, 16)
                    .background(
                        RoundedRectangle(cornerRadius: 30, style: .continuous)
                            .fill(Color(white: 0.038))
                            .strokeBorder(LinearGradient(colors: [Color(white: 0.29), Color(white: 0.06),
                                Color(white: 0.15)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 3)
                    )
                    .overlay(alignment: .leading) {
                        Capsule().fill(.black).frame(width: 11, height: min(56, size * 0.65))
                            .overlay(alignment: .top) { Circle().fill(Color(white: 0.14)).frame(width: 5).padding(.top, 4) }
                            .padding(.leading, 13)
                    }
                    .overlay(alignment: .trailing) {
                        Capsule().fill(.white.opacity(0.26)).frame(width: 4, height: min(88, size))
                            .padding(.trailing, 13)
                    }
                    .shadow(color: .black.opacity(0.32), radius: 12, y: 7)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                HStack(spacing: 12) {
                    Picker("Key layout", selection: Binding(get: { store.gridRows }, set: network.setGridRows)) {
                        Text("5 × 2").tag(2)
                        Text("5 × 3").tag(3)
                        Text("5 × 4").tag(4)
                    }
                    .labelsHidden().frame(width: 92)
                    .help("Change the layout on this Mac and the paired device.")

                    Spacer(minLength: 0)
                    if editable {
                        Text(editingHint(page, target: target)).lineLimit(2).multilineTextAlignment(.center)
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    if editable, let target {
                        Menu {
                            keyMenu(slot: target, page: page)
                        } label: {
                            Label("Key \(target + 1)", systemImage: "plus")
                        }
                        .frame(width: 98)
                        .help("Create a folder, link to another page or build a Multi Action.")
                    } else {
                        pageControls(page: page)
                    }
                }
                .font(.system(size: 12, weight: .medium))
                .frame(maxWidth: 700)
            }
            .padding(.horizontal, 18)
            .onChange(of: store.selectedPageID) { _, _ in clearSelection() }
            .onChange(of: rows) { _, _ in clearSelection() }
            .onAppear { network.previewing = runMode ? .run : .edit }
            .onDisappear { network.previewing = .hidden }
            .onChange(of: runMode) { _, _ in clearSelection(); network.previewing = runMode ? .run : .edit }
            .sheet(item: $options) { KeyOptions(pageID: page.id, key: $0) }
            .sheet(item: $editor) { request in
                if let kind = request.kind {
                    ToolEditor(page: page, slot: request.slot, kind: kind) { selectedSlot = nil }
                } else {
                    MultiActionEditor(page: page, slot: request.slot) { selectedSlot = nil }
                }
            }
            .alert("Create Folder", isPresented: Binding(get: { folderSlot != nil }, set: { if !$0 { folderSlot = nil } }),
                   presenting: folderSlot) { slot in
                TextField("Folder name", text: $folderName)
                Button("Cancel", role: .cancel) {}
                Button("Create") {
                    if store.selectedPageID == page.id {
                        store.createFolder(at: slot, name: folderName.trimmingCharacters(in: .whitespacesAndNewlines))
                    }
                }.disabled(folderName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            } message: { _ in
                Text("This adds a linked page with a Back key.")
            }
        }
    }

    private func gridKey(page: DeckPage, slot: Int, size: CGFloat, editable: Bool, target: Int?,
                         width: CGFloat, height: CGFloat) -> some View {
        let tile = page.key(at: slot, matching: nil)
        let face = tile.map { key in
            if case .tool(let tool) = key.tileType, tool.kind == .widget { return network.display(key) }
            return editable ? key : network.display(key)
        }
        return DeckKeyView(
            tile: face, slot: slot, size: min(size * 1.65, width, height),
            width: width, height: height, editable: editable,
            setLevel: { value in
                if let tile { network.setLevel(value, pageID: page.id, slot: slot, tileID: tile.id) }
            },
            selected: editable && target == slot,
            active: tile.map(network.isActive) ?? false,
            press: {
                if let tile, !editable {
                    network.trigger(pageID: page.id, slot: slot, tileID: tile.id)
                } else if tile != nil {
                    inspecting = slot
                } else {
                    selectedSlot = selectedSlot == slot ? nil : slot
                }
            },
            drop: { payload in
                guard store.selectedPageID == page.id,
                      store.activePage?.tiles[slot]?.id == tile?.id else { return }
                handleDropPayload(payload, into: slot)
                selectedSlot = nil
            }
        )
        .contextMenu {
            if editable { keyMenu(slot: slot, page: page) }
            else if let tile {
                ForEach(KeyInput.gestures, id: \.self) { kind in
                    if let step = tile.bindings?[kind] {
                        Button(KeyInput.title(kind) + " · " + step.label) {
                            network.input(KeyInput(kind: kind), pageID: page.id, slot: slot, tileID: tile.id)
                        }
                    }
                }
            }
        }
        .popover(isPresented: Binding(get: { inspecting == slot }, set: { if !$0 { inspecting = nil } })) {
            if let tile {
                TileInspectorPopover(tile: tile, slotIndex: slot, editSteps: {
                    inspecting = nil
                    if case .tool(let tool) = tile.tileType { editor = KeyEditorRequest(slot: slot, kind: tool.kind) }
                    else { editor = KeyEditorRequest(slot: slot, kind: nil) }
                }, options: {
                    inspecting = nil
                    options = tile
                }, replace: {
                    inspecting = nil
                    selectedSlot = slot
                })
                .frame(width: 300)
            }
        }
    }

    private func clearSelection() {
        options = nil
        selectedSlot = nil
        editor = nil
        inspecting = nil
        folderSlot = nil
    }

    private func editingHint(_ page: DeckPage, target: Int?) -> String {
        let rows = network.phoneRows ?? store.gridRows
        if !page.hasKeys(rows: rows) {
            return page.hasKeys(rows: 4) ? "Draft · Add a key in the first \(rows * 5) slots to show it on the phone."
                : "Draft · Add a key to include this page on the phone."
        }
        if let target { return "Choose an action for key \(target + 1) or drag it onto the deck." }
        return "Drag an action onto a key to replace it."
    }

    private func pageControls(page: DeckPage) -> some View {
        let pages = store.allPages
        let index = pages.firstIndex { $0.id == page.id } ?? 0
        return HStack {
            Button("Previous Page", systemImage: "chevron.left") {
                if index > 0 { store.selectedPageID = pages[index - 1].id }
            }.disabled(index == 0)
            Button("Next Page", systemImage: "chevron.right") {
                if index + 1 < pages.count { store.selectedPageID = pages[index + 1].id }
            }.disabled(index + 1 >= pages.count)
        }
        .labelStyle(.iconOnly)
    }

    @ViewBuilder
    private func keyMenu(slot: Int, page: DeckPage) -> some View {
        let key = page.tiles[slot]
        if let key {
            Button("Edit Key…", systemImage: "pencil") { inspecting = slot }
            Button("Size & Gestures…", systemImage: "hand.tap") { options = key }
            Button("Copy Key", systemImage: "doc.on.doc") { copiedKey = key }
        } else {
            Button("Create Folder…", systemImage: "folder.badge.plus") {
                folderName = ""
                folderSlot = slot
            }
        }
        if let copy = copiedKey {
            Button("Paste Key", systemImage: "doc.on.clipboard") {
                var newKey = copy
                newKey.id = UUID()
                store.assignTile(newKey, toSlot: slot)
                selectedSlot = nil
            }.disabled(!canPaste(copy, on: page))
        }
        Menu("Go to Page", systemImage: "folder") {
            ForEach(store.pages.filter { $0.id != page.id }) { other in
                Button(other.name) {
                    let link = TileType.pageLink(pageID: other.id, name: other.name)
                    store.assignTile(DeckTile(slotIndex: slot, tileType: link), toSlot: slot)
                    selectedSlot = nil
                }
            }
        }.disabled(store.pages.count < 2)
        Button("Multi Action…", systemImage: "square.stack.3d.up") { editor = KeyEditorRequest(slot: slot, kind: nil) }
        Divider()
        ForEach(DeckTool.Kind.allCases, id: \.self) { kind in
            Button(kind.title + "…", systemImage: kind.symbol) { editor = KeyEditorRequest(slot: slot, kind: kind) }
        }
        if key != nil {
            Divider()
            Button("Remove Key", systemImage: "trash", role: .destructive) {
                store.removeTile(atSlot: slot)
                selectedSlot = nil
            }
        }
    }

    private func canPaste(_ key: DeckTile, on page: DeckPage) -> Bool {
        if case .pageLink(let id, _) = key.tileType {
            return id != page.id && store.pages.contains { $0.id == id }
        }
        return true
    }

    private func handleDropPayload(_ payload: DragTilePayload, into slot: Int) {
        switch payload.kind {
        case .tool:
            if let kind = payload.tool { editor = KeyEditorRequest(slot: slot, kind: kind) }
        case .multiAction:
            editor = KeyEditorRequest(slot: slot, kind: nil)
        case .app:
            guard let bundleID = payload.bundleID, let name = payload.appName else { return }
            let appIcon: NSImage = AppsCache.shared.apps.first(where: { $0.bundleID == bundleID })?.icon ?? {
                guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return NSImage() }
                return NSImage.deckIcon(at: url)
            }()
            store.assignAppTile(bundleID: bundleID, name: name, icon: appIcon, toSlot: slot)
        case .control:
            guard let action = payload.control else { return }
            let tile = DeckTile(slotIndex: slot, tileType: .systemControl(action: action))
            store.assignTile(tile, toSlot: slot)
        case .website:
            guard let url = payload.url else { return }
            let name = payload.websiteName ?? url
            let cached = WebsiteIconLoader.cachedIconData(for: url)
            let tile = DeckTile(slotIndex: slot, tileType: .website(url: url, name: name), iconData: cached)
            store.assignTile(tile, toSlot: slot)
        case .existingTile:
            guard let sourceSlot = payload.sourceSlot, let sourceID = payload.sourceID,
                  store.activePage?.key(at: sourceSlot, matching: sourceID) != nil else { return }
            store.moveTile(from: sourceSlot, to: slot)
        case .shortcut:
            guard let name = payload.shortcutName else { return }
            let tile = DeckTile(slotIndex: slot, tileType: .shortcut(name: name))
            store.assignTile(tile, toSlot: slot)
        }
    }
}

private struct DeckKeyView: View {
    let tile: DeckTile?
    let slot: Int
    let size: CGFloat
    let width: CGFloat
    let height: CGFloat
    let editable: Bool
    let setLevel: (Int) -> Void
    let selected: Bool
    let active: Bool
    let press: () -> Void
    let drop: (DragTilePayload) -> Void

    @State private var targeted = false
    @State private var hovered = false
    @State private var dragLevel: Int?

    var body: some View {
        if editable {
            key
                .onDrag {
                    guard let tile else { return NSItemProvider() }
                    let payload = DragTilePayload(kind: .existingTile, bundleID: nil, appName: nil, control: nil,
                                                  url: nil, websiteName: nil, shortcutName: nil, sourceSlot: slot, sourceID: tile.id)
                    return payload.itemProvider
                }
                .onDrop(of: [UTType.data], isTargeted: $targeted) { providers in
                    guard let provider = providers.first else { return false }
                    provider.loadDataRepresentation(forTypeIdentifier: UTType.data.identifier) { data, _ in
                        guard let data, data.count <= 65_536,
                              let payload = try? JSONDecoder().decode(DragTilePayload.self, from: data) else { return }
                        DispatchQueue.main.async { drop(payload) }
                    }
                    return true
                }
        } else if let tile, tile.control != nil, let level = tile.level {
            key.highPriorityGesture(DragGesture(minimumDistance: 5)
                .onChanged { drag in
                    dragLevel = min(100, max(0, Int(((height - drag.location.y) * 100 / height).rounded())))
                }
                .onEnded { _ in
                    if let dragLevel { setLevel(dragLevel) }
                    dragLevel = nil
                })
                .accessibilityAdjustableAction { direction in
                    setLevel(min(100, max(0, level + (direction == .increment ? 5 : -5))))
                }
        } else if tile != nil {
            key
        } else {
            face.accessibilityHidden(true)
        }
    }

    private var key: some View {
        Button(action: press) { face }
            .buttonStyle(KeyPressStyle())
            .onHover { hovered = $0 }
            .accessibilityLabel("Key \(slot + 1), \(tile?.label ?? "empty")")
            .accessibilityValue(tile?.detail ?? (active ? "Active" : selected ? "Selected" : ""))
            .help(tile?.detail ?? tile?.label ?? "Choose key \(slot + 1)")
    }

    private var face: some View {
        let shape = RoundedRectangle(cornerRadius: min(size * 0.17, 24), style: .continuous)
        let tint = tile?.keyColor.flatMap { keyColors[$0] }
        let outline: Color = selected || targeted ? selectionRing : .white.opacity(active ? 0.68 : hovered ? 0.42 : 0.15)
        return ZStack {
            shape.fill(Color(white: tile == nil ? 0.067 : 0.143))
            if let tint { shape.fill(tint.opacity(0.37)) }
            if hovered { shape.fill(.white.opacity(0.06)) }
            if let tile {
                VStack(spacing: size * 0.035) {
                    if let level = dragLevel ?? tile.level, let style = tile.control {
                        LevelGauge(level: level, style: style, size: size, muted: active && dragLevel == nil)
                            .frame(height: size * 0.55)
                    } else if case .systemControl(let action) = tile.tileType, tile.hasCustomIcon != true {
                        VStack(spacing: 2) {
                            Image(systemName: action.keySymbol)
                                .font(.system(size: size * (tile.detail == nil ? 0.42 : 0.34), weight: .medium))
                            if let detail = tile.detail {
                                Text(detail).font(.system(size: size * 0.12, weight: .semibold)).monospacedDigit()
                                    .lineLimit(1).minimumScaleFactor(0.7)
                            }
                        }
                        .frame(height: size * 0.67)
                    } else if let detail = tile.detail, let samples = tile.samples, !samples.isEmpty {
                        MonitorGauge(detail: detail, samples: samples, side: size)
                            .frame(width: size * 0.83, height: size * 0.67)
                    } else if tile.progress == nil, let detail = tile.detail {
                        Text(detail).font(.system(size: size * 0.20, weight: .semibold, design: .rounded))
                            .monospacedDigit().minimumScaleFactor(0.54).lineLimit(2)
                            .frame(width: size * 0.88, height: size * 0.55)
                    } else if let data = tile.iconData, let image = TileImageCache.image(for: data) {
                        Image(nsImage: image).resizable().scaledToFit()
                            .frame(width: size * 0.72, height: size * 0.67)
                            .clipShape(RoundedRectangle(cornerRadius: size * 0.08))
                    } else {
                        Image(systemName: tile.tileType.systemImageName)
                            .font(.system(size: size * 0.42, weight: .medium))
                            .frame(height: size * 0.67)
                    }
                    if let progress = tile.progress {
                        ProgressView(value: Double(progress), total: 100)
                            .tint(.white).frame(width: size * 0.8, height: 2)
                    }
                    Text(tile.progress != nil ? tile.detail ?? tile.label : tile.label)
                        .font(.system(size: min(14, max(10, size * 0.11)), weight: .medium))
                        .lineLimit(1).minimumScaleFactor(0.82)
                        .frame(width: width * 0.88)
                }.foregroundStyle(.white)
            } else if editable {
                Image(systemName: targeted ? "arrow.down.circle.fill" : "plus")
                    .font(.system(size: size * 0.22, weight: .medium))
                    .foregroundStyle(selected || targeted ? selectionRing : .white.opacity(0.33))
            }
            if active {
                Circle().fill(.white).frame(width: size * 0.065, height: size * 0.065)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(size * 0.1)
            }
            shape.strokeBorder(outline, lineWidth: active || selected || targeted ? 2 : 1)
        }
        .frame(width: width, height: height)
        .background(shape.fill(.black).offset(y: 3))
        .contentShape(shape)
    }

}

private struct MonitorGauge: View {
    let detail: String
    let samples: [Int]
    let side: CGFloat

    var body: some View {
        let lines = detail.split(separator: "\n", maxSplits: 1)
        VStack(spacing: side * 0.025) {
            Text(lines.first ?? "")
                .font(.system(size: side * (lines.count > 1 ? 0.16 : 0.23), weight: .semibold, design: .rounded))
            if lines.count > 1 {
                Text(lines[1]).font(.system(size: side * 0.125, weight: .medium)).foregroundStyle(.white.opacity(0.76))
            }
            Canvas { context, size in
                let width = size.width, height = size.height
                var line = Path()
                var point = CGPoint.zero
                for (index, sample) in samples.enumerated() {
                    let x = samples.count == 1 ? width : width * CGFloat(index) / CGFloat(samples.count - 1)
                    point = CGPoint(x: x, y: height * (1 - CGFloat(sample) / 100))
                    if index == 0 { line.move(to: point) } else { line.addLine(to: point) }
                }
                var area = line
                area.addLine(to: CGPoint(x: width, y: height))
                area.addLine(to: CGPoint(x: 0, y: height))
                if samples.count > 1 { context.fill(area, with: .color(.accentColor.opacity(0.17))) }
                context.stroke(line, with: .color(.accentColor), style: StrokeStyle(lineWidth: max(1.2, side * 0.018), lineJoin: .round))
                let dot = CGRect(origin: point, size: .zero).insetBy(dx: -side * 0.022, dy: -side * 0.022)
                context.fill(Path(ellipseIn: dot), with: .color(.accentColor))
            }
            .padding(side * 0.025)
            .accessibilityHidden(true)
        }
        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.55)
    }
}

private struct LevelGauge: View {
    let level: Int
    let style: String
    let size: CGFloat
    let muted: Bool

    var body: some View {
        ZStack {
            if style == "dial" {
                let arc = Circle().trim(from: 0, to: 0.8)
                arc.stroke(.white.opacity(0.18), lineWidth: size * 0.052).rotationEffect(.degrees(126))
                Circle().trim(from: 0, to: Double(level) * 0.008)
                    .stroke(.white, style: StrokeStyle(lineWidth: size * 0.052, lineCap: .round))
                    .rotationEffect(.degrees(126))
            } else {
                ProgressView(value: Double(level), total: 100).tint(.white)
                    .frame(width: size * 0.72).offset(y: size * 0.17)
            }
            Text(muted ? "Mute" : "\(level)%")
                .font(.system(size: size * 0.145, weight: .bold, design: .rounded)).monospacedDigit()
        }
    }
}

private struct KeyPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .brightness(configuration.isPressed ? 0.12 : 0)
    }
}

// MARK: - Tile Inspector Popover

struct TileInspectorPopover: View {
    @EnvironmentObject var store: PageStore

    let tile: DeckTile
    let slotIndex: Int

    @Environment(\.dismiss) private var dismiss
    let editSteps: () -> Void
    let options: () -> Void
    let replace: () -> Void
    @State private var customLabel: String = ""
    @State private var showingIconCustomizer = false

    var body: some View {
        VStack(spacing: 16) {
            // Header / Preview
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.white.opacity(0.08))
                        .frame(width: 48, height: 48)

                    if let data = tile.iconData, let nsImage = TileImageCache.image(for: data) {
                        Image(nsImage: nsImage)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 40, height: 40)
                            .cornerRadius(8)
                    } else {
                        Image(systemName: tile.tileType.systemImageName)
                            .font(.system(size: 22, weight: .medium))
                            .foregroundStyle(.white)
                    }
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(tile.label)
                        .font(.headline)
                        .lineLimit(1)
                    Text(tile.tileType.defaultLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()
            }

            Divider()

            // Rename Field
            HStack {
                TextField("Custom Label", text: $customLabel)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit {
                        saveLabel()
                    }

                Button("Save") {
                    saveLabel()
                }
                .controlSize(.small)
                .disabled(customLabel == tile.label)
            }

            HStack(spacing: 12) {
                ForEach(["graphite", "blue", "teal", "violet", "amber", "red"], id: \.self) { name in
                    Button {
                        guard var updated = store.activePage?.key(at: slotIndex, matching: tile.id) else { return }
                        updated.keyColor = name == "graphite" ? nil : name
                        store.assignTile(updated, toSlot: slotIndex)
                    } label: {
                        Circle().fill(keyColors[name] ?? Color(white: 0.26))
                            .frame(width: 24, height: 24)
                            .overlay {
                                if name == tile.keyColor ?? "graphite" {
                                    Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.white)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(name.capitalized)
                }
            }
            if case .multiAction(let steps, let alternate) = tile.tileType {
                Button(alternate == nil ? "Edit \(steps.count) Steps…" : "Edit Switch…", systemImage: "square.stack.3d.up", action: editSteps)
            }
            if case .tool(let tool) = tile.tileType {
                Button("Edit \(tool.title)…", systemImage: tool.kind.symbol, action: editSteps)
            }

            VStack(spacing: 8) {
                Button {
                    showingIconCustomizer = true
                } label: {
                    Label("Change Icon / GIF…", systemImage: "photo")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
                .popover(isPresented: $showingIconCustomizer, arrowEdge: .top) {
                    IconCustomizerSheet(tile: tile, slotIndex: slotIndex)
                        .environmentObject(store)
                }

                Button(action: options) {
                    Label("Size & Gestures…", systemImage: "hand.tap")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)

                Button(action: replace) {
                    Label("Replace Tile…", systemImage: "arrow.triangle.2.circlepath")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)

                Button(role: .destructive) {
                    guard store.activePage?.key(at: slotIndex, matching: tile.id) != nil else { return }
                    store.removeTile(atSlot: slotIndex)
                    dismiss()
                } label: {
                    Label("Remove Tile", systemImage: "trash")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(16)
        .onAppear {
            customLabel = tile.customLabel ?? tile.label
        }
    }

    private func saveLabel() {
        guard var updated = store.activePage?.key(at: slotIndex, matching: tile.id) else { return }
        let name = customLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.customLabel = name.isEmpty || name == updated.tileType.defaultLabel ? nil : name
        store.assignTile(updated, toSlot: slotIndex)
        dismiss()
    }


}

// MARK: - Icon Customizer Sheet

struct IconCustomizerSheet: View {
    @EnvironmentObject var store: PageStore
    @State private var imageError: String?

    let tile: DeckTile
    let slotIndex: Int

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            Text("Customize Icon")
                .font(.headline)

            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.white.opacity(0.08))
                    .frame(width: 76, height: 76)
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(Color.white.opacity(0.15), lineWidth: 1)
                    )

                if let data = tile.iconData, let nsImage = TileImageCache.image(for: data) {
                    Image(nsImage: nsImage)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 54, height: 54)
                        .cornerRadius(10)
                } else {
                    Image(systemName: tile.tileType.systemImageName)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 36, height: 36)
                        .foregroundColor(.white)
                }
            }

            Text(tile.label)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            Divider()

            VStack(spacing: 8) {
                Button {
                    browseCustomIcon()
                } label: {
                    Label("Browse Image or GIF…", systemImage: "photo.badge.plus")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)

                if let imageError { Text(imageError).font(.caption).foregroundStyle(.orange) }
                if tile.hasCustomIcon == true {
                    Button(role: .destructive) {
                        resetIcon()
                    } label: {
                        Label("Reset Default Icon", systemImage: "arrow.counterclockwise")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .padding(20)
        .frame(width: 270)
    }

    private func browseCustomIcon() {
        let panel = NSOpenPanel()
        panel.title = "Select Tile Icon or GIF"
        panel.allowedContentTypes = [.image, .gif, .png, .jpeg, .heic, .webP, .svg]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canCreateDirectories = false

        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let bytes = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes <= 8 * 1024 * 1024,
              let data = try? Data(contentsOf: url), let image = NSImage(data: data),
              image.size.width > 0, image.size.height > 0 else {
            imageError = "Choose a valid image up to 8 MB."
            return
        }
        let isGIF = data.starts(with: Data("GIF8".utf8))
        guard !isGIF || DeckProfile.validImage(data) else {
            imageError = "Choose a smaller GIF, up to 1 MB and 64 megapixels across all frames."
            return
        }
        if isGIF { saveIcon(data); return }
        func render(_ side: CGFloat) -> Data? {
            let scale = side / max(image.size.width, image.size.height)
            let size = CGSize(width: max(1, round(image.size.width * scale)), height: max(1, round(image.size.height * scale)))
            guard let icon = image.pngData(size: size), DeckProfile.validImage(icon) else { return nil }
            return icon
        }
        guard let icon = render(512) ?? render(384) else {
            imageError = "Couldn’t read this image."
            return
        }
        saveIcon(icon)
    }

    private func resetIcon() { saveIcon(nil) }

    private func saveIcon(_ data: Data?) {
        guard var current = store.activePage?.key(at: slotIndex, matching: tile.id) else { return }
        current.hasCustomIcon = data != nil
        current.iconData = data
        store.assignTile(current, toSlot: slotIndex)
        dismiss()
    }
}

extension TileType {
    var systemImageName: String {
        switch self {
        case .pageLink: return "folder.fill"
        case .multiAction(_, let alternate): return alternate == nil ? "square.stack.3d.up.fill" : "arrow.triangle.2.circlepath"
        case .tool(let tool): return tool.kind.symbol
        case .app: return "app.dashed"
        case .website: return "globe"
        case .shortcut: return "bolt.fill"
        case .browserControl(let action):
            switch action {
            case .back: return "arrow.left"
            case .forward: return "arrow.right"
            case .refresh: return "arrow.clockwise"
            case .newTab: return "plus"
            case .closeTab: return "xmark"
            default: return "safari"
            }
        case .systemControl(let action):
            return action.defaultSystemImageName
        case .obsControl(let action):
            return action.defaultSystemImageName
        case .discordControl(let action):
            return action.defaultSystemImageName
        }
    }
}
