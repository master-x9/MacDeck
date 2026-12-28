import AppKit
import ApplicationServices

nonisolated enum WindowPosition: String, Codable, CaseIterable, Sendable {
    case left = "Left half", right = "Right half", top = "Top half", bottom = "Bottom half"
    case topLeft = "Top left", topRight = "Top right", bottomLeft = "Bottom left", bottomRight = "Bottom right"
    case center = "Center", maximize = "Fill screen", next = "Next display"

    @MainActor private static var artwork: [Self: Data] = [:]

    @MainActor var icon: Data? {
        if let image = Self.artwork[self] { return image }
        if self == .next { return SFSymbolIconGenerator.generate(symbolName: "display.2") }
        let size = CGSize(width: 180, height: 180)
        let image = NSImage(size: size, flipped: true) { _ in
            let screen = CGRect(x: 12, y: 31, width: 156, height: 118)
            let border = NSBezierPath(roundedRect: screen, xRadius: 17, yRadius: 17)
            NSColor.white.set()
            border.lineWidth = 9
            border.stroke()
            let window = screen.insetBy(dx: 35, dy: 28)
            let region = frame(for: window, in: screen.insetBy(dx: 9, dy: 9)).insetBy(dx: 4, dy: 4)
            NSBezierPath(roundedRect: region, xRadius: 7, yRadius: 7).fill()
            return true
        }
        let data = image.pngData(size: size)
        Self.artwork[self] = data
        return data
    }

    func frame(for window: CGRect, in work: CGRect) -> CGRect {
        let w = work.width / 2, h = work.height / 2
        let size = CGSize(width: min(window.width, work.width), height: min(window.height, work.height))
        switch self {
        case .left: return CGRect(x: work.minX, y: work.minY, width: w, height: work.height)
        case .right: return CGRect(x: work.midX, y: work.minY, width: w, height: work.height)
        case .top: return CGRect(x: work.minX, y: work.minY, width: work.width, height: h)
        case .bottom: return CGRect(x: work.minX, y: work.midY, width: work.width, height: h)
        case .topLeft: return CGRect(x: work.minX, y: work.minY, width: w, height: h)
        case .topRight: return CGRect(x: work.midX, y: work.minY, width: w, height: h)
        case .bottomLeft: return CGRect(x: work.minX, y: work.midY, width: w, height: h)
        case .bottomRight: return CGRect(x: work.midX, y: work.midY, width: w, height: h)
        case .center, .next:
            return CGRect(x: work.midX - size.width / 2, y: work.midY - size.height / 2, width: size.width, height: size.height)
        case .maximize: return work
        }
    }
}

nonisolated struct SavedWindow: Codable, Hashable, Sendable {
    let app: String
    let name: String
    let display: String
    let x, y, width, height: Double

    init(app: String, name: String, display: String, frame: CGRect, work: CGRect) {
        self.app = app
        self.name = name
        self.display = display
        width = min(1, frame.width / work.width)
        height = min(1, frame.height / work.height)
        x = max(0, min(1 - width, (frame.minX - work.minX) / work.width))
        y = max(0, min(1 - height, (frame.minY - work.minY) / work.height))
    }

    var isValid: Bool {
        !app.isEmpty && app.count <= 255 && name.count <= 255 && display.count <= 255 &&
            x >= 0 && y >= 0 && width > 0 && height > 0 && x + width <= 1.00001 && y + height <= 1.00001
    }

    func frame(in work: CGRect) -> CGRect {
        CGRect(x: work.minX + x * work.width, y: work.minY + y * work.height,
               width: width * work.width, height: height * work.height)
    }
}

nonisolated struct WindowLayout: Sendable {
    private struct Application: Sendable {
        let id, name: String
        let pid: pid_t
    }
    private struct Screen: Sendable {
        let id: String
        let work: CGRect
    }
    private let screens: [Screen]
    private let apps: [Application]
    private let foreground: pid_t?

    @MainActor init(target: NSRunningApplication? = nil) {
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        screens = NSScreen.screens.map {
            let frame = $0.visibleFrame
            let id = ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.stringValue ?? $0.localizedName
            // Accessibility uses the top left of the primary screen as its origin.
            return Screen(id: id, work: CGRect(x: frame.minX, y: top - frame.maxY, width: frame.width, height: frame.height))
        }
        foreground = target?.processIdentifier
        let candidates = target.map { [$0] } ?? NSWorkspace.shared.runningApplications
        apps = candidates.compactMap { app in
            guard app.activationPolicy == .regular, !app.isHidden, app.processIdentifier != getpid(),
                  let id = app.bundleIdentifier else { return nil }
            return Application(id: id, name: app.localizedName ?? id, pid: app.processIdentifier)
        }
    }

    private static func focusedWindow(_ pid: pid_t) -> AXUIElement? {
        let owner = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(owner, 0.25)
        var item: CFTypeRef?
        if AXUIElementCopyAttributeValue(owner, kAXFocusedWindowAttribute as CFString, &item) != .success {
            AXUIElementCopyAttributeValue(owner, kAXMainWindowAttribute as CFString, &item)
        }
        guard let item, CFGetTypeID(item) == AXUIElementGetTypeID() else { return nil }
        return (item as! AXUIElement)
    }

    static func isFullScreen(_ pid: pid_t) -> Bool {
        guard let window = focusedWindow(pid) else { return false }
        AXUIElementSetMessagingTimeout(window, 0.25)
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(window, "AXFullScreen" as CFString, &value) == .success
            && value as? Bool == true
    }

    private func element(_ app: Application) -> (AXUIElement, CGRect, Int)? {
        guard !screens.isEmpty, let window = Self.focusedWindow(app.pid) else { return nil }
        var position: CFTypeRef?, dimensions: CFTypeRef?
        var point = CGPoint.zero, size = CGSize.zero
        guard AXUIElementCopyAttributeValue(window, kAXPositionAttribute as CFString, &position) == .success,
              AXUIElementCopyAttributeValue(window, kAXSizeAttribute as CFString, &dimensions) == .success,
              let position, let dimensions, CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(dimensions) == AXValueGetTypeID(),
              AXValueGetValue(position as! AXValue, .cgPoint, &point),
              AXValueGetValue(dimensions as! AXValue, .cgSize, &size), size.width > 0, size.height > 0 else { return nil }
        let frame = CGRect(origin: point, size: size)
        let index = screens.firstIndex { $0.work.contains(CGPoint(x: frame.midX, y: frame.midY)) } ?? 0
        return (window, frame, index)
    }

    func capture() throws -> [SavedWindow] {
        guard AXIsProcessTrusted() else { throw DeckError("Allow Accessibility for MacDeck to capture windows.") }
        var saved = [SavedWindow]()
        for app in apps where !saved.contains(where: { $0.app == app.id }) {
            guard let (_, frame, index) = element(app) else { continue }
            let screen = screens[index]
            saved.append(SavedWindow(app: app.id, name: app.name, display: screen.id, frame: frame, work: screen.work))
            if saved.count == 12 { break }
        }
        guard !saved.isEmpty else { throw DeckError("Open the app windows you want to arrange first.") }
        return saved
    }

    private func place(_ window: AXUIElement, frame: CGRect) -> Bool {
        var point = frame.integral.origin, size = frame.integral.size
        guard let position = AXValueCreate(.cgPoint, &point), let dimensions = AXValueCreate(.cgSize, &size) else { return false }
        AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, dimensions)
        guard AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position) == .success else { return false }
        return AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, dimensions) == .success
    }

    func apply(_ tool: DeckTool) throws {
        guard AXIsProcessTrusted(), tool.isValid else { throw DeckError("Allow Accessibility for MacDeck to move windows.") }
        if tool.kind == .window, let position = WindowPosition(rawValue: tool.option) {
            guard let app = apps.first(where: { $0.pid == foreground }),
                  let (window, frame, index) = element(app) else { throw DeckError("Focus an app window first.") }
            if position == .next && screens.count < 2 { throw DeckError("Connect another display first.") }
            let work = screens[position == .next ? (index + 1) % screens.count : index].work
            guard place(window, frame: position.frame(for: frame, in: work)) else { throw DeckError("This window can’t be resized.") }
        } else if let windows = tool.windows {
            var missed = 0
            for saved in windows {
                guard let app = apps.first(where: { $0.id == saved.app }),
                      let (window, _, _) = element(app),
                      let screen = screens.first(where: { $0.id == saved.display }) ?? screens.first,
                      place(window, frame: saved.frame(in: screen.work)) else { missed += 1; continue }
            }
            if missed > 0 { throw DeckError("Couldn’t move \(missed) of \(windows.count) windows. Open them and exit full screen first.") }
        }
    }
}
