//
//  NSImage+PNGData.swift
//  PhoneDeck (macOS Host)
//
//  Converts an NSImage to 128×128 PNG Data suitable for storing on
//  DeckTile.iconData and serializing over the WebSocket wire.
//

import AppKit

extension SystemControlAction {
    private static var glyphs: [Self: Data] = [:]

    var phoneGlyph: Data? {
        if let data = Self.glyphs[self] { return data }
        let data = NSImage.sfSymbolPNGData(named: keySymbol, pointSize: 144, weight: .medium,
                                         size: CGSize(width: 224, height: 224))
        Self.glyphs[self] = data
        return data
    }
}

extension NSImage {
    nonisolated static let deckArtworkSize = CGSize(width: 256, height: 256)

    /// A tinted Dock can turn every app key gray. Prefer the app's original artwork.
    nonisolated static func deckIcon(at url: URL) -> NSImage {
        if let bundle = Bundle(url: url),
           let name = bundle.object(forInfoDictionaryKey: "CFBundleIconFile") as? String,
           !name.isEmpty, !name.contains("/"),
           let file = bundle.url(forResource: (name as NSString).deletingPathExtension, withExtension: "icns"),
           let image = NSImage(contentsOf: file) {
            return image
        }
        return NSWorkspace.shared.icon(forFile: url.path)
    }

    /// Renders the image into a 128×128 bitmap and returns PNG-encoded `Data`.
    ///
    /// This is the conversion step between `NSWorkspace.shared.icon(forFile:)`
    /// (which returns `NSImage`) and `DeckTile.iconData` (which is `Data?`).
    /// Doing the render once at assignment time avoids image work on every sync.
    nonisolated func pngData(size: CGSize = CGSize(width: 128, height: 128)) -> Data? {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width),
            pixelsHigh: Int(size.height),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }

        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else {
            NSGraphicsContext.restoreGraphicsState()
            return nil
        }
        context.imageInterpolation = .high
        NSGraphicsContext.current = context
        draw(
            in: NSRect(origin: .zero, size: size),
            from: NSRect(origin: .zero, size: self.size),
            operation: .sourceOver,
            fraction: 1.0
        )
        NSGraphicsContext.restoreGraphicsState()

        return rep.representation(using: .png, properties: [:])
    }
    
    /// The phone tints the mask using the same control colors as the editor.
    static func sfSymbolPNGData(named name: String, pointSize: CGFloat = 60, weight: NSFont.Weight = .light,
                                size: CGSize = CGSize(width: 128, height: 128)) -> Data? {
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) else {
            return nil
        }
        
        let finalImage = NSImage(size: size, flipped: false) { bounds in
            let scale = min(1, size.width * 0.9 / image.size.width, size.height * 0.9 / image.size.height)
            let imageSize = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            let targetRect = NSRect(
                x: (size.width - imageSize.width) / 2.0,
                y: (size.height - imageSize.height) / 2.0,
                width: imageSize.width,
                height: imageSize.height
            )

            // Tint the drawn pixels, so fractional image bounds never leave a hairline box.
            image.draw(in: targetRect)
            NSColor.white.setFill()
            bounds.fill(using: .sourceIn)
            return true
        }
        
        return finalImage.pngData(size: size)
    }
}
