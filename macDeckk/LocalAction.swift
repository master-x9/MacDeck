import SwiftUI

// A deck (including imported JSON) contains only a reference. Paths and argument lists are local.
nonisolated struct LocalAction: Codable, Equatable, Sendable {
    var path = ""
    var arguments = ""
    var directory = ""
    var mode = "run"

    var argv: [String] { arguments.split(whereSeparator: \.isNewline).map(String.init) }
    var isValid: Bool {
        guard [path, arguments, directory].allSatisfy({ !$0.utf8.contains(0) && $0.utf8.count <= 8192 }),
              path.hasPrefix("/"), FileManager.default.fileExists(atPath: path) else { return false }
        if mode == "open" { return true }
        var folder = ObjCBool(false)
        guard mode == "run", argv.count <= 64,
              FileManager.default.fileExists(atPath: path, isDirectory: &folder), !folder.boolValue,
              FileManager.default.isExecutableFile(atPath: path) else { return false }
        return directory.isEmpty || (directory.hasPrefix("/") && FileManager.default.fileExists(atPath: directory, isDirectory: &folder) && folder.boolValue)
    }

    func store() throws -> String {
        guard isValid else { throw DeckError("Choose a local file or an executable program and a valid working folder.") }
        let id = UUID().uuidString
        UserDefaults.standard.set(try JSONEncoder().encode(self), forKey: "macdeck.local.\(id)")
        return id
    }

    static func load(_ tool: DeckTool) -> LocalAction? {
        guard tool.kind == .developer, tool.isValid,
              let data = UserDefaults.standard.data(forKey: "macdeck.local.\(tool.target)"),
              let action = try? JSONDecoder().decode(Self.self, from: data),
              action.mode == tool.option else { return nil }
        return action
    }

    @MainActor func run(onFinish: (@MainActor (String?) -> Void)?) -> String? {
        guard isValid else { return "Check the file and working directory in the key editor." }
        let url = URL(fileURLWithPath: path)
        if mode == "open" {
            guard NSWorkspace.shared.open(url) else { return "Couldn’t open this item." }
            onFinish?(nil)
            return nil
        }
        let process = Process()
        process.executableURL = url
        process.arguments = argv
        process.currentDirectoryURL = directory.isEmpty ? url.deletingLastPathComponent() : URL(fileURLWithPath: directory)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { job in
            let status = job.terminationStatus
            Task { @MainActor in onFinish?(status == 0 ? nil : "Local task exited with status \(status).") }
        }
        do { try process.run() } catch { return "Couldn’t start the selected program." }
        return nil
    }
}

struct LocalActionFields: View {
    @Binding var action: LocalAction

    var body: some View {
        Picker("Action", selection: $action.mode) {
            Text("Run program").tag("run")
            Text("Open file or folder").tag("open")
        }.pickerStyle(.segmented)
        .onChange(of: action.mode) { _, mode in action = LocalAction(mode: mode) }
        HStack {
            TextField("Local path", text: $action.path).textFieldStyle(.roundedBorder)
            Button("Choose…") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = action.mode == "open"
                if panel.runModal() == .OK, let url = panel.url { action.path = url.path }
            }
        }
        if action.mode == "run" {
            Text("Arguments · one per line").font(.headline)
            TextEditor(text: $action.arguments).font(.body.monospaced())
                .frame(height: 85).accessibilityLabel("Arguments")
            HStack {
                TextField("Working folder (optional)", text: $action.directory).textFieldStyle(.roundedBorder)
                Button("Browse…") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = true
                    panel.canChooseFiles = false
                    if panel.runModal() == .OK, let url = panel.url { action.directory = url.path }
                }
            }
        }
        Text("The paired phone can trigger this exact task. Choose only trusted programs. Paths and arguments stay on this Mac in plain text. Avoid secrets.")
            .foregroundStyle(.secondary)
    }
}
