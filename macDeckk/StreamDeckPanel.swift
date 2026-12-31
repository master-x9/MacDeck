import AppKit
import ImageIO

// Hardware gets a 72 or 96 px JPEG. Read the larger original only for the visible
// layer, with the same action, state and coordinates. Never forward action settings.
nonisolated struct StreamDeckPanel: Sendable {
    struct Key: Sendable {
        let id: UUID
        let column, row, state: Int
        var liveTitle: String? = nil
    }
    let device: String
    let id: UUID
    let keys: [Key]

    // Older clients omit the PID and use the Module for their 15-key layout.
    static func product(rows: Int, pid: Int?) -> String? {
        switch (rows, pid) {
        case (2, nil), (2, 154): return "154/MN"
        case (3, 128): return "128/MC"
        case (3, nil), (3, 185): return "185/MC"
        default: return nil
        }
    }

    // A phone can keep its 20-key MacDeck grid while showing either Elgato model.
    static func rows(for samples: Data?, fallback: Int) -> Int? {
        switch samples?.count {
        case 8 * 64: return 2
        case 15 * 64: return 3
        case nil: return (2...3).contains(fallback) ? fallback : nil
        default: return nil
        }
    }

    func artwork(root: URL, rows: Int, slots: Int = 0x7fff, samples: Data? = nil) -> [StreamDeckArtwork] {
        guard rows == 2 || rows == 3, keys.count <= 15,
              let profiles = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return [] }
        for folder in profiles where folder.pathExtension == "sdProfile" {
            let layer = folder.appendingPathComponent("Profiles/\(id.uuidString)")
            guard FileManager.default.fileExists(atPath: layer.path),
                  let profile = Self.manifest(folder),
                  (profile["Device"] as? [String: Any])?["UUID"] as? String == device,
                  let controllers = Self.manifest(layer)?["Controllers"] as? [[String: Any]],
                  let actions = controllers.first(where: { $0["Type"] as? String == "Keypad" })?["Actions"] as? [String: Any]
            else { continue }
            let columns = rows == 2 ? 4 : 5
            var remaining = 1_048_576
            var spotify: SpotifyKeyArtwork?
            return keys.compactMap { key in
                guard (0..<columns).contains(key.column), (0..<rows).contains(key.row),
                      slots & (1 << (key.row * columns + key.column)) != 0,
                      let action = actions["\(key.column),\(key.row)"] as? [String: Any],
                      let value = action["ActionID"] as? String, UUID(uuidString: value) == key.id,
                      let states = action["States"] as? [[String: Any]], states.indices.contains(key.state) else { return nil }
                var state = states[key.state]
                if let live = key.liveTitle, !live.isEmpty { state["Title"] = live }
                let name = state["Image"] as? String ?? ""
                let slot = key.row * columns + key.column
                if name.isEmpty {
                    let plugins = root.deletingLastPathComponent().appendingPathComponent("Plugins")
                    let type = action["UUID"] as? String
                    let settings = action["Settings"] as? [String: Any]
                    let isQueue = type == "com.elgato.spotify.queue"
                    let isCover = type == "com.elgato.spotify.player-control" && settings?["showArtwork"] as? Bool == true
                    let sample = samples.flatMap { data in
                        data.count == rows * columns * 64 ? Array(data[(slot * 64)..<(slot * 64 + 64)]) : nil
                    }
                    if (isQueue || isCover), let sample {
                        if spotify == nil { spotify = SpotifyKeyArtwork(root: root.deletingLastPathComponent()) }
                        if isQueue, let png = spotify?.queue(sample), png.count <= remaining {
                            remaining -= png.count
                            return StreamDeckArtwork(slot: slot, image: png, title: nil, fontSize: 11,
                                                     alignment: "bottom", color: "#ffffff", queue: true)
                        }
                    }
                    guard var icon = Self.pluginIcon(plugins, action, key.state, slot, rows) else { return nil }
                    if icon.meter != true, state["ShowTitle"] as? Bool != false, let title = key.liveTitle, !title.isEmpty {
                        icon.title = String(title.prefix(128))
                    }
                    if isCover, let sample, let cover = spotify?.cover(sample: sample) {
                        icon.background = cover.data
                        icon.coverSource = cover.source
                    }
                    let size = icon.image.count + (icon.alternate?.count ?? 0) + (icon.background?.count ?? 0)
                    guard size <= remaining else { return nil }
                    remaining -= size
                    return icon
                }
                guard name.hasPrefix("Images/"), !name.dropFirst(7).contains("/"), !name.contains("\0"),
                      let bytes = Self.image(layer.appendingPathComponent(name)), bytes.count <= remaining else { return nil }
                remaining -= bytes.count
                let title = state["ShowTitle"] as? Bool == false ? nil : state["Title"] as? String
                return StreamDeckArtwork(slot: slot, image: bytes,
                    title: title.map { String($0.prefix(128)) }, fontSize: state["FontSize"] as? Int ?? 11,
                    alignment: state["TitleAlignment"] as? String ?? "bottom", color: state["TitleColor"] as? String ?? "#ffffff")
            }
        }
        return []
    }

    // Use the plugin’s state image where available. Some plugins generate keys from bundled vectors.
    // The phone checks the pixels against the actual key before displaying one.
    private static func pluginIcon(_ plugins: URL, _ action: [String: Any], _ state: Int, _ slot: Int, _ rows: Int) -> StreamDeckArtwork? {
        guard let type = action["UUID"] as? String, let states = action["States"] as? [[String: Any]],
              states.indices.contains(state) else { return nil }
        let style = states[state]
        let discord = "com.elgato.discord.sdPlugin/images/actions/"
        let spotify = "com.elgato.spotify.sdPlugin/imgs/"
        var title: String?
        var overlay = false
        var path: String?
        var png: Data?
        var alternate: Data?
        switch type {
        case "com.elgato.streamdeck.system.openapp":
            guard let settings = action["Settings"] as? [String: Any],
                  let bundleID = settings["bundle_id"] as? String else { return nil }
            png = applicationIcon(bundleID)
        case "com.elgato.streamdeck.page.previous", "com.elgato.streamdeck.page.next",
             "com.elgato.streamdeck.profile.backtoparent":
            png = navigation(type)
        case "com.nativehardwaremonitor.cpu", "com.nativehardwaremonitor.ram":
            guard (action["Settings"] as? [String: Any])?["graphStyle"] as? String == "area",
                  let label = style["Title"] as? String, ["CPU", "RAM"].contains(label),
                  style["TitleAlignment"] as? String == "top", style["ShowTitle"] as? Bool != false,
                  let sheet = rows == 2 ? neoNumbers : classicNumbers else { return nil }
            return StreamDeckArtwork(slot: slot, image: sheet, title: label, fontSize: 9,
                                     alignment: "top", color: "#ffffff", meter: true)
        case "com.elgato.discord.pushto.talk": path = discord + "pushtotalk_\(state)"
        case "com.elgato.discord.pushto.mute": path = discord + "pushtomute_\(state)"
        case "com.elgato.discord.pushtotalktoggle": path = discord + "ptttoggle_\(state)"
        case "com.elgato.discord.volumecontrolbutton": path = discord + "volumeControl"
        case "com.elgato.discord.mute": path = discord + "mute_\(state)"
        case "com.elgato.discord.deafen": path = discord + "deafen_\(state)"
        case "com.elgato.spotify.shuffle" where state < 3:
            path = spotify + "shuffle/" + ["off", "on", "disabled"][state]
        case "com.elgato.spotify.repeat" where state < 4:
            path = spotify + "repeat/" + ["off", "playlist", "single", "disabled"][state]
        case "com.elgato.spotify.like" where state < 2:
            path = spotify + "like/" + ["off", "on"][state]
        case "com.elgato.spotify.volume":
            guard let step = (action["Settings"] as? [String: Any])?["volumeStep"] as? Int,
                  (-100...100).contains(step), step != 0 else { return nil }
            title = String(step)
            path = spotify + (step < 0 ? "volume/down" : "volume/up")
        case "com.elgato.spotify.player-control":
            let settings = action["Settings"] as? [String: Any]
            switch settings?["multimediaCommand"] as? String {
            case "previousTrack": path = spotify + "playback/previous"
            case "nextTrack": path = spotify + "playback/next"
            case "togglePlayPause":
                // Spotify uses a single action state for both glyphs.
                path = spotify + "playback/play"
                alternate = image(plugins.appendingPathComponent(spotify + "playback/pause.svg"))
            default: return nil
            }
            overlay = true
        default:
            png = installedIcon(plugins, action, type, state)
        }
        if let path { png = image(plugins.appendingPathComponent(path + ".svg")) }
        guard let png else { return nil }
        if style["ShowTitle"] as? Bool != false, let custom = style["Title"] as? String, !custom.isEmpty {
            title = String(custom.prefix(128))
        }
        return StreamDeckArtwork(slot: slot, image: png, title: title, fontSize: style["FontSize"] as? Int ?? 12,
            alignment: style["TitleAlignment"] as? String ?? "bottom", color: style["TitleColor"] as? String ?? "#ffffff",
            overlay: overlay, alternate: alternate, appIcon: type == "com.elgato.streamdeck.system.openapp" ? true : nil)
    }

    // Resolve only installed applications. Never open a path or URL from action settings.
    private static let applicationIcons: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.totalCostLimit = 8 * 1024 * 1024
        return cache
    }()

    private static func applicationIcon(_ id: String) -> Data? {
        guard (1...255).contains(id.utf8.count),
              id.range(of: #"^[A-Za-z0-9_-]+([.][A-Za-z0-9_-]+)+$"#, options: .regularExpression) != nil,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id),
              url.isFileURL, url.pathExtension == "app", Bundle(url: url)?.bundleIdentifier == id else { return nil }
        let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let key = (id + "-" + String(date?.timeIntervalSince1970 ?? 0)) as NSString
        if let hit = applicationIcons.object(forKey: key) { return hit as Data }
        let icon = NSImage.deckIcon(at: url)
        for side in [384, 288, 224] {
            guard let png = icon.pngData(size: CGSize(width: side, height: side)), png.count <= 128 * 1024 else { continue }
            applicationIcons.setObject(png as NSData, forKey: key, cost: png.count)
            return png
        }
        return nil
    }

    private static func navigation(_ type: String) -> Data? {
        let symbol: String
        if type.hasSuffix(".backtoparent") {
            symbol = #"<path d="M62 56L52 70H72Z" fill="white"/><path d="M62 68V78Q62 82 66 82H88" stroke="white"/>"#
        } else {
            let line = type.hasSuffix(".next") ? "M65 56L81 72L65 88" : "M79 56L63 72L79 88"
            symbol = "<rect x=\"45\" y=\"45\" width=\"54\" height=\"54\" rx=\"6\" fill=\"white\"/><path d=\"\(line)\" stroke=\"black\"/>"
        }
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="144" height="144" fill="none"
        stroke-width="4" stroke-linecap="round" stroke-linejoin="round">\(symbol)</svg>
        """
        return NSImage(data: Data(svg.utf8))?.pngData(size: CGSize(width: 448, height: 448))
    }

    private static func installedIcon(_ plugins: URL, _ action: [String: Any], _ type: String, _ state: Int) -> Data? {
        let uuid = (action["Plugin"] as? [String: Any])?["UUID"] as? String ?? type.split(separator: ".").dropLast().joined(separator: ".")
        guard type.hasPrefix(uuid + "."), (1...160).contains(uuid.count),
              uuid.range(of: "^[a-zA-Z0-9_-]+([.][a-zA-Z0-9_-]+)+$", options: .regularExpression) != nil else { return nil }
        let bundle = plugins.appendingPathComponent(uuid + ".sdPlugin")
        guard let actions = manifest(bundle)?["Actions"] as? [[String: Any]],
              let definition = actions.first(where: { $0["UUID"] as? String == type }),
              let states = definition["States"] as? [[String: Any]], states.indices.contains(state),
              let path = states[state]["Image"] as? String, (1...256).contains(path.count),
              path.range(of: #"^[a-zA-Z0-9_ +.-]+(/[a-zA-Z0-9_ +.-]+)*$"#, options: .regularExpression) != nil,
              !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { return nil }
        let base = path.hasSuffix(".png") || path.hasSuffix(".svg") ? String(path.dropLast(4)) : path
        for ext in [".svg", "@3x.png", "@2x.png", ".png"] {
            if let data = image(bundle.appendingPathComponent(base + ext)) { return data }
        }
        return nil
    }

    private static func image(_ file: URL) -> Data? {
        if file.pathExtension.lowercased() == "svg" {
            guard let svg = read(file, limit: 65_536),
                  let text = String(data: svg, encoding: .utf8)?.lowercased(), text.hasPrefix("<svg"),
                  text.range(of: #"<[!?]|href|script|<image|<foreignobject|style|&|\\|url\s*\(\s*[^#]"#,
                             options: .regularExpression) == nil,
                  let vector = NSImage(data: svg), vector.size.width == vector.size.height,
                  (1...512).contains(vector.size.width),
                  let png = vector.pngData(size: CGSize(width: 448, height: 448)), png.count <= 262144 else { return nil }
            return png
        }
        guard ["png", "jpg", "jpeg"].contains(file.pathExtension.lowercased()),
              let bytes = read(file, limit: 8 * 1024 * 1024),
              let source = CGImageSourceCreateWithData(bytes as CFData, nil), CGImageSourceGetCount(source) == 1,
              let type = CGImageSourceGetType(source) as String?, type == "public.png" || type == "public.jpeg",
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = info[kCGImagePropertyPixelWidth] as? Int, let height = info[kCGImagePropertyPixelHeight] as? Int,
              (1...8192).contains(width), (1...8192).contains(height), width * height <= 32_000_000,
              max(width, height) > 96 else { return nil }
        if type == "public.png", width == height, width <= 512, bytes.count <= 262144 { return bytes }

        // Fit the original inside a square, respecting camera orientation and the phone's PNG limit.
        let side = min(max(width, height), 448)
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: side]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let size = CGSize(width: side, height: side)
        let w = CGFloat(thumbnail.width), h = CGFloat(thumbnail.height)
        let rect = CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
        let image = NSImage(size: size, flipped: false) { _ in
            NSGraphicsContext.current?.cgContext.draw(thumbnail, in: rect)
            return true
        }
        if let data = image.pngData(size: size), data.count <= 262144 { return data }
        let smaller = min(240, side)
        return image.pngData(size: CGSize(width: smaller, height: smaller))
    }

    // Match the plugin's Mac font at native LCD resolution. The phone keeps the
    // original frame unless both the digits and the graph confirm the reading.
    private static let classicNumbers = numbers(72)
    private static let neoNumbers = numbers(96)
    private static func numbers(_ side: Int) -> Data? {
        let samples = (0...100).map { n in
            "<text x=\"\(72 + n % 5 * 144)\" y=\"\(30 + n / 5 * 36)\">\(n)%</text>"
        }.joined()
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="720" height="756">
        <rect width="720" height="756" fill="#1a1a1a"/>
        <g fill="white" font-family="Arial" font-size="36" font-weight="bold" text-anchor="middle">\(samples)</g>
        </svg>
        """
        return NSImage(data: Data(svg.utf8))?.pngData(size: CGSize(width: side * 5, height: side / 4 * 21))
    }

    private static func manifest(_ folder: URL) -> [String: Any]? {
        guard let data = read(folder.appendingPathComponent("manifest.json"), limit: 4_194_304) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    static func read(_ file: URL, limit: Int) -> Data? {
        guard file.resolvingSymlinksInPath().path == file.standardizedFileURL.path,
              let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), info.isRegularFile == true,
              let size = info.fileSize, size > 0, size <= limit, let data = try? Data(contentsOf: file),
              data.count == size else { return nil }
        return data
    }
}
