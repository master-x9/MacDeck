import Foundation

nonisolated struct DeckTool: Codable, Hashable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case text, volume, sound, widget, window, workspace, spotify, developer, home, switchApp, trackpad

        var title: String {
            switch self {
            case .text: "Text"
            case .volume: "Audio Mixer"
            case .sound: "Soundboard"
            case .widget: "System Monitor"
            case .window: "Move Window"
            case .workspace: "Restore Workspace"
            case .spotify: "Spotify"
            case .developer: "Local Task"
            case .home: "Home Assistant"
            case .switchApp: "Switch App"
            case .trackpad: "Trackpad"
            }
        }
        var symbol: String {
            switch self {
            case .text: "text.cursor"
            case .volume: "slider.vertical.3"
            case .sound: "waveform"
            case .widget: "gauge.with.dots.needle.50percent"
            case .window: "macwindow"
            case .workspace: "rectangle.3.group"
            case .spotify: "music.note"
            case .developer: "terminal"
            case .home: "house.fill"
            case .switchApp: "macwindow.on.rectangle"
            case .trackpad: "hand.draw"
            }
        }
    }

    var kind: Kind
    var target: String
    var option: String
    var windows: [SavedWindow]? = nil

    static let spotifyOptions = ["playPause": "Now Playing", "previous": "Previous", "next": "Next", "shuffle": "Shuffle", "repeat": "Repeat"]

    enum Metric: String, Codable, CaseIterable, Sendable {
        case cpu = "CPU", memory = "Memory", battery = "Battery", download = "Download", upload = "Upload", clock = "Clock"
    }

    var title: String { kind == .widget ? target : kind.title }
    var canSequence: Bool { [.text, .sound, .window, .workspace, .spotify, .developer, .home, .switchApp].contains(kind) || option == "mute" }

    var isValid: Bool {
        guard !target.isEmpty, !target.utf8.contains(0), kind == .workspace || windows == nil else { return false }
        switch kind {
        case .text:
            return target.utf8.count <= 16_384 && ["paste", "copy"].contains(option)
        case .volume:
            return target.utf8.count <= 255 && ["dial", "slider", "mute"].contains(option)
        case .switchApp:
            return target == "front" && ["next", "previous"].contains(option)
        case .trackpad:
            return target == "pointer" && option == "trackpad"
        case .home:
            return HomeServer.valid(target, service: option)
        case .developer:
            return ["open", "run"].contains(option) && UUID(uuidString: target) != nil
        case .spotify:
            return target == "spotify" && Self.spotifyOptions[option] != nil
        case .window:
            return target == "front" && WindowPosition(rawValue: option) != nil
        case .workspace:
            guard let windows, (1...12).contains(windows.count) else { return false }
            return target == "saved" && option == "restore" && windows.allSatisfy(\.isValid) &&
                   Set(windows.map(\.app)).count == windows.count
        case .widget:
            return Metric(rawValue: target) != nil && option == "readout"
        case .sound:
            if option == "stop" { return target == "all" }
            return ["toggle", "restart"].contains(option) && target.hasPrefix("/") &&
                ["wav", "mp3", "m4a", "aac", "aif", "aiff", "caf", "flac"].contains(URL(fileURLWithPath: target).pathExtension.lowercased())
        }
    }

    var acceptsLevel: Bool { kind == .volume && option != "mute" && isValid }
}

nonisolated struct KeyState: Equatable, Sendable {
    var detail: String
    var samples: [Int]?
    var active = false
    var level: Int?
    var progress: Int?
    var artwork: Data?
}

nonisolated struct DeckError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
