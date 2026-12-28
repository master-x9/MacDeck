import AppKit
import ImageIO

actor SpotifyBridge {
    static let shared = SpotifyBridge()
    private var trackID: String?
    private var title = ""
    private var duration = 0.0
    private var artwork: Data?
    private var coverTask: Task<Void, Never>?
    private var keyCovers: [Data: Data] = [:]

    nonisolated static func progress(position: Double, length: Double) -> Int {
        guard position.isFinite, length.isFinite, length > 0 else { return 0 }
        // Spotify desktop reports track duration in milliseconds and position in seconds.
        return Int((min(1, max(0, position / (length / 1000))) * 100).rounded())
    }

    // Four-character event identifiers come from the desktop app's Spotify.sdef.
    nonisolated private static func code(_ string: String) -> OSType {
        string.utf8.reduce(0) { $0 << 8 | UInt32($1) }
    }

    nonisolated static func property(_ name: String, track: Bool = false) throws -> NSAppleEventDescriptor {
        let value = NSAppleEventDescriptor.record()
        value.setDescriptor(.init(typeCode: typeProperty), forKeyword: AEKeyword(keyAEDesiredClass))
        value.setDescriptor(.init(enumCode: OSType(formPropertyID)), forKeyword: AEKeyword(keyAEKeyForm))
        value.setDescriptor(.init(typeCode: code(name)), forKeyword: AEKeyword(keyAEKeyData))
        value.setDescriptor(track ? try property("pTrk") : .null(), forKeyword: AEKeyword(keyAEContainer))
        guard let descriptor = value.coerce(toDescriptorType: DescType(typeObjectSpecifier)) else {
            throw DeckError("Couldn’t build a Spotify property request.")
        }
        return descriptor
    }

    private func event(_ pid: pid_t, _ suite: String, _ action: String, target: NSAppleEventDescriptor? = nil,
                       value: NSAppleEventDescriptor? = nil) throws -> NSAppleEventDescriptor? {
        let message = NSAppleEventDescriptor(eventClass: Self.code(suite), eventID: Self.code(action),
            targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid), returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID))
        if let target { message.setParam(target, forKeyword: AEKeyword(keyDirectObject)) }
        if let value { message.setParam(value, forKeyword: AEKeyword(keyAEData)) }
        let reply = try message.sendEvent(options: [.waitForReply, .neverInteract], timeout: 1)
        guard (reply.paramDescriptor(forKeyword: AEKeyword(keyErrorNumber))?.int32Value ?? 0) == 0 else {
            throw DeckError("Spotify rejected the command.")
        }
        return reply.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))
    }

    private func read(_ pid: pid_t, _ key: String, track: Bool = false) throws -> NSAppleEventDescriptor? {
        try event(pid, "core", "getd", target: Self.property(key, track: track))
    }

    func press(_ action: String) async throws {
        guard let pid = await Self.process else { throw DeckError("Open Spotify on your Mac first.") }
        do {
            switch action {
            case "playPause": _ = try event(pid, "spfy", "PlPs")
            case "next": _ = try event(pid, "spfy", "Next")
            case "previous": _ = try event(pid, "spfy", "Prev")
            case "shuffle", "repeat":
                let key = action == "shuffle" ? "pShu" : "pRep"
                guard let current = try read(pid, key) else { throw DeckError("Unavailable") }
                _ = try event(pid, "core", "setd", target: Self.property(key), value: .init(boolean: !current.booleanValue))
            default: throw DeckError("Unknown command.")
            }
        } catch { throw DeckError("Spotify didn’t respond. Check playback and Automation permission for MacDeck.") }
    }

    @MainActor private static var process: pid_t? {
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.spotify.client").first?.processIdentifier
    }

    func snapshot(_ options: Set<String>) async -> [String: KeyState] {
        guard let pid = await Self.process else { return [:] }
        var states = [String: KeyState]()
        do {
            if options.contains("playPause") {
                let playing = try read(pid, "pPlS")?.enumCodeValue == Self.code("kPSP")
                let id = try read(pid, "ID  ", track: true)?.stringValue
                if id != trackID {
                    let name = try read(pid, "pnam", track: true)?.stringValue ?? "Spotify"
                    let artist = try read(pid, "pArt", track: true)?.stringValue ?? ""
                    duration = try read(pid, "pDur", track: true)?.doubleValue ?? 0
                    title = String((name + (artist.isEmpty ? "" : " · " + artist)).prefix(128))
                    trackID = id
                    artwork = nil
                    coverTask?.cancel()
                    if let address = try? read(pid, "aUrl", track: true)?.stringValue {
                        coverTask = Task {
                            let image = try? await Self.cover(address)
                            if !Task.isCancelled && self.trackID == id { self.artwork = image }
                        }
                    }
                }
                let position = try read(pid, "pPos")?.doubleValue ?? 0
                states["playPause"] = KeyState(detail: id == nil ? "No track" : title, active: playing,
                    progress: Self.progress(position: position, length: duration), artwork: artwork)
            }
            for key in options.intersection(["shuffle", "repeat"]) {
                let active = try read(pid, key == "shuffle" ? "pShu" : "pRep")?.booleanValue ?? false
                states[key] = KeyState(detail: active ? "On" : "Off", active: active)
            }
        } catch {
            for key in options where states[key] == nil { states[key] = KeyState(detail: "Check Spotify") }
        }
        return states
    }

    nonisolated static func coverURL(_ address: String) -> URL? {
        guard let url = URL(string: address), url.scheme == "https", url.host == "i.scdn.co", url.path.hasPrefix("/image/"),
              url.user == nil, url.password == nil, url.port == nil else { return nil }
        return url
    }

    private static let artworkSession = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)

    func keyCover(_ thumbnail: Data, source: URL?) async -> Data? {
        // After a skip the previous key has the same thumbnail but no longer has a queue URL.
        if let data = keyCovers[thumbnail] { return data }
        guard let source, let data = try? await Self.cover(source.absoluteString, original: true) else { return nil }
        if keyCovers.count >= 8, let key = keyCovers.keys.first { keyCovers.removeValue(forKey: key) }
        keyCovers[thumbnail] = data
        return data
    }

    nonisolated private static func cover(_ address: String, original: Bool = false) async throws -> Data? {
        guard let url = coverURL(address) else { return nil }
        let (bytes, response) = try await artworkSession.bytes(for: URLRequest(url: url, timeoutInterval: 5))
        guard (response as? HTTPURLResponse)?.statusCode == 200, response.mimeType?.hasPrefix("image/") == true,
              response.expectedContentLength <= 3_000_000 else { return nil }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 3_000_000 else { return nil }
            data.append(byte)
        }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        if original {
            guard CGImageSourceGetType(source) as String? == "public.jpeg",
                  let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = info[kCGImagePropertyPixelWidth] as? Int, (145...1024).contains(width),
                  info[kCGImagePropertyPixelHeight] as? Int == width else { return nil }
            if data.count <= 262144 { return data }
            guard let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  let jpeg = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.94]),
                  jpeg.count <= 262144 else { return nil }
            return jpeg
        }
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceThumbnailMaxPixelSize: 128] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return nil }
        return NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
}
