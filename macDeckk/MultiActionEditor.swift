import SwiftUI

struct MultiActionEditor: View {
    @EnvironmentObject private var store: PageStore
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var apps = AppsCache.shared

    let pageID: UUID
    let slot: Int
    let original: DeckTile?
    let onSave: () -> Void
    @State private var name: String
    @State private var first: [DeckStep]
    @State private var second: [DeckStep] = []
    @State private var secondName = "Off"
    @State private var switching = false
    @State private var editingSecond = false

    private var steps: [DeckStep] {
        get { editingSecond ? second : first }
        nonmutating set { if editingSecond { second = newValue } else { first = newValue } }
    }

    private var alternate: SwitchSide? {
        switching ? SwitchSide(label: secondName.trimmingCharacters(in: .whitespacesAndNewlines), steps: second) : nil
    }

    private var action: TileType { .multiAction(steps: first, alternate: alternate) }

    init(page: DeckPage, slot: Int, onSave: @escaping () -> Void) {
        pageID = page.id
        self.slot = slot
        self.onSave = onSave
        original = page.tiles[slot]
        if let original, case .multiAction(let saved, let alternate) = original.tileType {
            _first = State(initialValue: saved)
            if let alternate {
                _second = State(initialValue: alternate.steps)
                _secondName = State(initialValue: alternate.label)
                _switching = State(initialValue: true)
            }
            _name = State(initialValue: original.label)
        } else {
            let first = original.flatMap { key in
                key.tileType.canSequence ? DeckStep(action: key.tileType, label: key.label, delayMs: 0) : nil
            }
            _first = State(initialValue: first.map { [$0] } ?? [])
            _name = State(initialValue: "Multi Action")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(action.defaultLabel).font(.title2.bold())
                Spacer()
                Toggle("Alternate on success", isOn: $switching)
                    .toggleStyle(.switch).controlSize(.small)
                    .onChange(of: switching) { editingSecond = false }
            }
            if switching {
                Picker("Side", selection: $editingSecond) {
                    Text("First · \(first.count)").tag(false)
                    Text("Second · \(second.count)").tag(true)
                }.pickerStyle(.segmented).labelsHidden()
            }
            TextField("Key name", text: editingSecond ? $secondName : $name).textFieldStyle(.roundedBorder)
            HStack {
                Text("Steps").font(.headline)
                Text("\(steps.count) / \(DeckStep.limit)").foregroundStyle(.secondary)
                Spacer()
                Menu("Add Step", systemImage: "plus") { stepMenu }
                    .fixedSize().disabled(steps.count >= DeckStep.limit)
            }
            if steps.isEmpty {
                ContentUnavailableView(switching ? "Add at least one action per side" : "Add two or more actions", systemImage: "square.stack.3d.up",
                    description: Text("Choose controls, apps or copies of keys from your pages."))
                    .frame(height: 200)
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(steps.indices, id: \.self) { index in
                            stepRow(index)
                        }
                    }.padding(2)
                }.frame(height: min(306, CGFloat(steps.count) * 48))
            }
            Text("Wait 0–60,000 ms before each step. Tap the key again to cancel the remaining steps.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save Key", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!action.isValid || name.count > 100 ||
                              name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(22).frame(width: 536)
        .background(Color(white: 0.12))
        .onAppear { apps.loadIfNeeded() }
    }

    @ViewBuilder private var stepMenu: some View {
        Menu("Controls") {
            ForEach(SystemControlAction.allCases, id: \.self) { control in
                let action = TileType.systemControl(action: control)
                if action.canSequence { Button(control.displayName) { append(action) } }
            }
        }
        Menu("Apps") {
            ForEach(apps.apps, id: \.bundleID) { app in
                Button(app.name) { append(.app(bundleIdentifier: app.bundleID, name: app.name)) }
            }
        }
        Menu("OBS") {
            ForEach([OBSControlAction.startRecording, .stopRecording, .toggleStreaming, .toggleMicMute, .toggleReplayBuffer], id: \.self) { action in
                Button(action.displayName) { append(.obsControl(action: action)) }
            }
            ForEach(store.obsMonitor.scenes, id: \.self) { scene in
                Button("Scene · \(scene)") { append(.obsControl(action: .switchScene(name: scene))) }
            }
        }
        Divider()
        ForEach(store.pages) { page in
            let keys = page.tiles.compactMap { $0 }.filter { $0.tileType.canSequence }
            if !keys.isEmpty {
                Menu("Copy from \(page.name)") {
                    ForEach(keys) { key in
                        Button("\(key.slotIndex + 1) · \(key.label)") { append(key.tileType, label: key.label) }
                    }
                }
            }
        }
    }

    private func stepRow(_ index: Int) -> some View {
        HStack(spacing: 8) {
            Text("\(index + 1)").foregroundStyle(.secondary).monospacedDigit().frame(width: 20)
            Image(systemName: steps[index].action.systemImageName).frame(width: 20)
            Text(steps[index].label).lineLimit(1)
            Spacer()
            Text("Wait").foregroundStyle(.secondary)
            TextField("0", text: Binding(
                get: { steps.indices.contains(index) && steps[index].delayMs >= 0 ? String(steps[index].delayMs) : "" },
                set: { value in
                    guard steps.indices.contains(index), value.allSatisfy(\.isNumber) else { return }
                    steps[index].delayMs = Int(value) ?? -1
                }
            ))
                .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width: 62)
                .accessibilityLabel("Wait before step \(index + 1) in milliseconds")
            Text("ms").foregroundStyle(steps[index].isValid ? Color.secondary : .red)
            Button("Move up", systemImage: "chevron.up") { steps.swapAt(index, index - 1) }
                .disabled(index == 0)
            Button("Move down", systemImage: "chevron.down") { steps.swapAt(index, index + 1) }
                .disabled(index + 1 == steps.count)
            Button("Remove", systemImage: "minus.circle") { steps.remove(at: index) }
        }
        .labelStyle(.iconOnly).controlSize(.small)
        .padding(7).background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
    }

    private func append(_ type: TileType, label: String? = nil) {
        guard steps.count < DeckStep.limit, type.canSequence else { return }
        steps.append(DeckStep(action: type, label: label ?? type.defaultLabel, delayMs: steps.isEmpty ? 0 : 250))
    }

    private func save() {
        guard store.selectedPageID == pageID, store.activePage?.tiles[slot]?.id == original?.id else { return }
        var key = DeckTile(slotIndex: slot, tileType: action,
                           customLabel: name.trimmingCharacters(in: .whitespacesAndNewlines),
                           keyColor: original?.keyColor ?? "violet")
        key.retainOptions(from: original)
        store.assignTile(key, toSlot: slot)
        onSave()
        dismiss()
    }
}
