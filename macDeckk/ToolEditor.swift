import SwiftUI
import UniformTypeIdentifiers

struct ToolEditor: View {
    @EnvironmentObject private var store: PageStore
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var apps = AppsCache.shared

    let pageID: UUID
    let slot: Int
    let original: DeckTile?
    let onSave: () -> Void
    @State private var name: String
    @State private var tool: DeckTool
    @State private var local = LocalAction()
    @State private var capturing = false
    @State private var error: String?

    init(page: DeckPage, slot: Int, kind: DeckTool.Kind, onSave: @escaping () -> Void) {
        pageID = page.id
        self.slot = slot
        original = page.tiles[slot]
        self.onSave = onSave
        if let original, case .tool(let previous) = original.tileType, previous.kind == kind {
            _tool = State(initialValue: previous)
            if kind == .developer {
                _local = State(initialValue: LocalAction.load(previous) ?? LocalAction(mode: previous.option))
            }
            _name = State(initialValue: original.label)
        } else {
            _name = State(initialValue: "")
            switch kind {
            case .trackpad: _tool = State(initialValue: DeckTool(kind: kind, target: "pointer", option: "trackpad"))
            case .switchApp: _tool = State(initialValue: DeckTool(kind: kind, target: "front", option: "next"))
            case .home: _tool = State(initialValue: DeckTool(kind: kind, target: "", option: "toggle"))
            case .developer: _tool = State(initialValue: DeckTool(kind: kind, target: "", option: "run"))
            case .spotify: _tool = State(initialValue: DeckTool(kind: kind, target: "spotify", option: "playPause"))
            case .window: _tool = State(initialValue: DeckTool(kind: kind, target: "front", option: WindowPosition.left.rawValue))
            case .workspace: _tool = State(initialValue: DeckTool(kind: kind, target: "saved", option: "restore"))
            case .widget: _tool = State(initialValue: DeckTool(kind: kind, target: "CPU", option: "readout"))
            case .sound: _tool = State(initialValue: DeckTool(kind: kind, target: "", option: "toggle"))
            case .text: _tool = State(initialValue: DeckTool(kind: kind, target: "", option: "paste"))
            case .volume: _tool = State(initialValue: DeckTool(kind: kind, target: "system", option: "dial"))
            }
        }
    }

    private var gestureConflict: Bool {
        guard tool.acceptsLevel, let original, case .tool(let prior) = original.tileType,
              prior.kind == .volume, let bindings = original.bindings else { return false }
        return bindings["up"] != nil || bindings["down"] != nil
    }

    private var suggestedName: String {
        if tool.kind == .developer && !local.path.isEmpty { return URL(fileURLWithPath: local.path).lastPathComponent }
        if tool.kind == .volume {
            return tool.target == "system" ? "Volume" : apps.apps.first { $0.bundleID == tool.target }?.name ?? "App volume"
        }
        if tool.kind == .home && !tool.target.isEmpty {
            return (tool.target.components(separatedBy: ".").last ?? "Home").replacingOccurrences(of: "_", with: " ").capitalized
        }
        if tool.kind == .switchApp { return tool.option == "next" ? "Next app" : "Previous app" }
        if tool.kind == .window { return tool.option }
        if tool.kind == .spotify { return DeckTool.spotifyOptions[tool.option] ?? "Spotify" }
        if tool.kind == .sound {
            if tool.option == "stop" { return "Stop sounds" }
            if !tool.target.isEmpty { return URL(fileURLWithPath: tool.target).deletingPathExtension().lastPathComponent }
        }
        return tool.title
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(tool.title, systemImage: tool.kind.symbol).font(.title2.bold())
            LabeledContent("Key name") {
                TextField(suggestedName, text: $name).textFieldStyle(.roundedBorder)
            }
            Divider()
            switch tool.kind {
            case .trackpad:
                Text("On Android, tap this key for a trackpad. Move with one finger, scroll with two and tap to click. Requires Accessibility permission on this Mac.")
            case .switchApp:
                Picker("Direction", selection: $tool.option) {
                    Text("Next app").tag("next")
                    Text("Previous app").tag("previous")
                }.pickerStyle(.segmented)
                Text("Sends ⌘Tab or ⌘⇧Tab. Requires Accessibility permission.")
            case .home: HomeFields(tool: $tool)
            case .developer:
                LocalActionFields(action: $local)
                if let error { Text(error).foregroundStyle(.orange) }
            case .spotify:
                Picker("Spotify", selection: $tool.option) {
                    ForEach(["playPause", "previous", "next", "shuffle", "repeat"], id: \.self) { key in
                        Text(DeckTool.spotifyOptions[key] ?? key).tag(key)
                    }
                }
                Text("Open the Spotify desktop app and allow Automation access. Now Playing shows cover art, track details and progress. Press it to play or pause.")
            case .window:
                Picker("Position", selection: $tool.option) {
                    ForEach(WindowPosition.allCases, id: \.self) { position in
                        Text(position.rawValue).tag(position.rawValue)
                    }
                }
                Text("Moves the front window of the last active app. Requires Accessibility permission.")
            case .workspace:
                Button("Capture Open Windows", systemImage: "rectangle.3.group", action: capture)
                    .disabled(capturing)
                if capturing { ProgressView().controlSize(.small) }
                if let error { Text(error).foregroundStyle(.orange) }
                if let windows = tool.windows, !windows.isEmpty {
                    ScrollView {
                        VStack(spacing: 8) {
                            ForEach(windows, id: \.app) { saved in
                                HStack {
                                    Text(saved.name).lineLimit(1)
                                    Spacer()
                                    Text("\(Int((saved.width * 100).rounded()))% × \(Int((saved.height * 100).rounded()))%")
                                        .foregroundStyle(.secondary)
                                    Button("Exclude \(saved.name)", systemImage: "minus.circle") {
                                        tool.windows?.removeAll { $0.app == saved.app }
                                    }.labelStyle(.iconOnly).buttonStyle(.plain)
                                }
                            }
                        }.padding(6)
                    }.frame(height: min(CGFloat(windows.count) * 32 + 8, 195))
                }
                Text("Capture up to 12 visible apps, one window per app. Restore moves open windows. If a display is missing, its windows move to the primary display.")
            case .widget:
                Picker("Show", selection: $tool.target) {
                    ForEach(DeckTool.Metric.allCases, id: \.self) { metric in
                        Text(metric.rawValue).tag(metric.rawValue)
                    }
                }
                Text("Updates while the deck is in use. Tap the key to refresh.")
            case .sound:
                Picker("On press", selection: $tool.option) {
                    Text("Play / stop").tag("toggle")
                    Text("Restart").tag("restart")
                    Text("Stop all").tag("stop")
                }.pickerStyle(.segmented)
                .onChange(of: tool.option) { old, new in
                    if new == "stop" { tool.target = "all" }
                    else if old == "stop" { tool.target = "" }
                }
                if tool.option != "stop" {
                    HStack {
                        Button("Choose Sound…") {
                            let panel = NSOpenPanel()
                            panel.allowedContentTypes = [.audio]
                            if panel.runModal() == .OK, let url = panel.url { tool.target = url.path }
                        }
                        Text(tool.target.isEmpty ? "No sound selected" : URL(fileURLWithPath: tool.target).lastPathComponent)
                            .lineLimit(1).truncationMode(.middle)
                    }
                    Text("Choose a WAV, MP3, M4A, AAC, AIFF, CAF or FLAC file up to 100 MB. The file stays on this Mac.")
                }
            case .text:
                Picker("On press", selection: $tool.option) {
                    Text("Paste").tag("paste")
                    Text("Copy only").tag("copy")
                }.pickerStyle(.segmented)
                TextEditor(text: $tool.target)
                    .font(.body.monospaced()).frame(height: 132).padding(6)
                    .background(.background, in: RoundedRectangle(cornerRadius: 6))
                    .accessibilityLabel("Text to insert")
                Text("Writes to the clipboard. Paste also presses ⌘V in the last active app. Snippets are saved in plain text. Avoid passwords and other secrets.")
                Text("\(tool.target.utf8.count) / 16,384 bytes").foregroundStyle(tool.target.utf8.count > 16_384 ? Color.red : .secondary)
            case .volume:
                Picker("Output", selection: $tool.target) {
                    Text("System volume").tag("system")
                    Divider()
                    if tool.target != "system", !apps.apps.contains(where: { $0.bundleID == tool.target }) {
                        Text(tool.target).tag(tool.target)
                    }
                    ForEach(apps.apps.filter { $0.bundleID != Bundle.main.bundleIdentifier }, id: \.bundleID) { app in
                        Text(app.name).tag(app.bundleID)
                    }
                }
                Picker("Control", selection: $tool.option) {
                    Text("Dial").tag("dial")
                    Text("Slider").tag("slider")
                    Text("Mute").tag("mute")
                }.pickerStyle(.segmented)
                Text("Tap to mute or restore. Drag a dial or slider to adjust the level.")
                if gestureConflict {
                    Text("Remove swipe up and down in Size & Gestures before using a dial or slider.")
                        .foregroundStyle(.orange)
                }
                if tool.target != "system" {
                    Text("Play audio in the app first. The mixer uses System Audio Recording permission to adjust this app on a stereo output. Set it to 100% to release the route.")
                }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save Key", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled((tool.kind == .developer ? local.path.isEmpty : !tool.isValid) || name.count > 100 || capturing || gestureConflict)
            }
        }
        .padding(22).frame(width: 468)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color(white: 0.12))
        .onAppear { apps.loadIfNeeded() }
    }

    private func capture() {
        let layout = WindowLayout()
        capturing = true
        error = nil
        Task {
            defer { capturing = false }
            do { tool.windows = try await Task.detached { try layout.capture() }.value }
            catch { self.error = error.localizedDescription }
        }
    }

    private func save() {
        guard store.selectedPageID == pageID, store.activePage?.tiles[slot]?.id == original?.id else { return }
        if tool.kind == .developer {
            do {
                if LocalAction.load(tool) != local { tool.target = try local.store() }
                tool.option = local.mode
            } catch { self.error = error.localizedDescription; return }
        }
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var key = DeckTile(slotIndex: slot, tileType: .tool(tool), customLabel: label.isEmpty ? suggestedName : label,
                           keyColor: original?.keyColor ?? "teal")
        key.retainOptions(from: original)
        store.assignTile(key, toSlot: slot)
        onSave()
        dismiss()
    }
}
