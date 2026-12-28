import AppKit
import CryptoKit
import ImageIO

// Only for visible Spotify keys. Validate the plugin's local cache against what
// the hardware actually received before sharing an image with the paired phone.
nonisolated struct SpotifyKeyArtwork {
    private struct Track: Decodable {
        let title, artist: String?
        let artworkUrl: String?
    }
    private struct Queue: Decodable { let items: [Track] }
    private struct Image: Decodable {
        let artworkHash: String
        let accessedAt: Int64
    }
    private let items: [Track]
    private let index: [String: Image]
    private let thumbs: URL

    init(root: URL) {
        let data = root.appendingPathComponent("Data/com.elgato.spotify")
        let cache = data.appendingPathComponent("spotify-track-cache")
        thumbs = cache.appendingPathComponent("thumbs")
        let entries = StreamDeckPanel.read(cache.appendingPathComponent("images-index.json"), limit: 2_097_152)
        index = entries.flatMap { try? JSONDecoder().decode([String: Image].self, from: $0) } ?? [:]
        let folders = (try? FileManager.default.contentsOfDirectory(at: data, includingPropertiesForKeys: nil)) ?? []
        let queues = folders.prefix(64).compactMap { folder -> (URL, Date)? in
            let url = folder.appendingPathComponent("spotify-collections/spotify/queue.json")
            guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return nil }
            return (url, date)
        }
        items = queues.max { $0.1 < $1.1 }.flatMap { StreamDeckPanel.read($0.0, limit: 524288) }
            .flatMap { try? JSONDecoder().decode(Queue.self, from: $0).items } ?? []
    }

    func cover(sample: [UInt8]) -> (data: Data, source: URL?)? {
        guard sample.count == 64, let low = sample.min(), let high = sample.max(), high - low > 12 else { return nil }
        // The queue file and the playback keys can advance on different frames.
        var best: (data: Data, source: URL?, error: Int)?
        var checked = Set<String>()
        for track in items.prefix(4) {
            guard let address = track.artworkUrl, let url = SpotifyBridge.coverURL(address),
                  url.absoluteString == "https://i.scdn.co/image/" + url.lastPathComponent,
                  Self.validID(url.lastPathComponent) else { continue }
            // Spotify uses the MD5 of the URL as its cache key.
            let id = Insecure.MD5.hash(data: Data(address.utf8)).map { String(format: "%02x", $0) }.joined()
            guard let entry = index[id], checked.insert(entry.artworkHash).inserted,
                  let (data, error) = thumbnail(entry, sample), error < (best?.error ?? 18) else { continue }
            if error < 5 { return (data, url) }
            best = (data, url, error)
        }
        // Older covers may have only a thumbnail. Never guess a network URL.
        for entry in index.values.sorted(by: { $0.accessedAt > $1.accessedAt }).prefix(24) {
            guard checked.insert(entry.artworkHash).inserted, let candidate = thumbnail(entry, sample),
                  candidate.error < min(12, best?.error ?? 12) else { continue }
            best = (candidate.data, nil, candidate.error)
            if candidate.error < 3 { break }
        }
        return best.map { ($0.data, $0.source) }
    }

    private static func validID(_ text: String) -> Bool {
        text.utf8.count == 40 && text.allSatisfy(\.isHexDigit)
    }

    private func thumbnail(_ entry: Image, _ sample: [UInt8]) -> (data: Data, error: Int)? {
        guard Self.validID(entry.artworkHash),
              let data = StreamDeckPanel.read(thumbs.appendingPathComponent(entry.artworkHash + ".jpg"), limit: 131072),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == "public.jpeg",
              let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              info[kCGImagePropertyPixelWidth] as? Int == 144, info[kCGImagePropertyPixelHeight] as? Int == 144,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return (data, Self.error(image, sample, cover: true))
    }

    // Compare block averages. Ignore the playback control in the middle of a cover.
    private static func error(_ image: CGImage, _ sample: [UInt8], cover: Bool) -> Int {
        guard sample.count == 64, let context = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8,
              bytesPerRow: 32, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else { return .max }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: 8, height: 8))
        var error = 0
        for i in 0..<64 {
            // The paused badge covers nearly 80% of the key's diameter.
            let x = i % 8 * 2 - 7, y = i / 8 * 2 - 7
            if cover && x * x + y * y < 44 { continue }
            let mean = (Int(bytes[i * 4]) + Int(bytes[i * 4 + 1]) + Int(bytes[i * 4 + 2])) / 3
            error += abs(mean - Int(sample[i]))
        }
        return error / (cover ? 32 : 64)
    }

    func queue(_ sample: [UInt8]) -> Data? {
        guard !items.isEmpty, sample.count == 64, sample.max() ?? 0 > 42,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 432, pixelsHigh: 432,
                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                  bytesPerRow: 0, bitsPerPixel: 0), let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        NSColor.black.setFill()
        NSRect(x: 0, y: 0, width: 432, height: 432).fill()
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        for (row, track) in items.prefix(3).enumerated() {
            guard let title = track.title, let artist = track.artist else { return nil }
            let y = 432 - CGFloat(row * 132)
            let green = NSColor(srgbRed: 0.114, green: 0.725, blue: 0.329, alpha: 1)
            String(title.prefix(160)).draw(in: NSRect(x: 22, y: y - 106, width: 392, height: 78),
                withAttributes: [.font: NSFont.boldSystemFont(ofSize: 58),
                                 .foregroundColor: row == 0 ? green : NSColor.white, .paragraphStyle: style])
            String(artist.prefix(160)).draw(in: NSRect(x: 22, y: y - 162, width: 392, height: 63),
                withAttributes: [.font: NSFont.systemFont(ofSize: 48), .foregroundColor: NSColor(white: 0.68, alpha: 1),
                                 .paragraphStyle: style])
        }
        guard let image = rep.cgImage, Self.error(image, sample, cover: false) <= 18 else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}
