import SwiftUI

@MainActor
enum PermissionTray {
    enum Pane: String {
        case accessibility = "Accessibility"
        case screenRecording = "Screen & System Audio Recording"

        var isGranted: Bool {
            switch self {
            case .accessibility: AXIsProcessTrusted()
            case .screenRecording: CGPreflightScreenCaptureAccess()
            }
        }

        var settingsURL: URL {
            let suffix = self == .accessibility ? "Accessibility" : "ScreenCapture"
            return URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_\(suffix)")!
        }
    }

    private static let panel: NSPanel = {
        let window = NSPanel(contentRect: .zero, styleMask: [.titled, .closable, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.title = "MacDeck Permissions"
        window.isReleasedWhenClosed = false
        window.isFloatingPanel = true
        window.hidesOnDeactivate = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        return window
    }()

    static func open(_ pane: Pane) {
        if pane.isGranted { panel.close() } else { present(pane) }
        NSWorkspace.shared.open(pane.settingsURL)
    }

    @discardableResult
    static func present(_ pane: Pane, isGranted: @escaping @MainActor (Pane) -> Bool = { $0.isGranted }) -> NSPanel {
        let screen = NSScreen.main
        let content = NSHostingView(rootView: TrayContent(pane: pane))
        panel.contentView = content
        panel.setContentSize(content.fittingSize)
        if !panel.isVisible, let frame = screen?.visibleFrame {
            panel.setFrameTopLeftPoint(NSPoint(x: frame.minX + 16, y: frame.maxY - 40))
        }
        panel.orderFrontRegardless()
        Task { @MainActor in
            // A new request reuses this panel. Only the current request may dismiss it.
            while panel.isVisible && panel.contentView === content {
                if isGranted(pane) {
                    panel.close()
                    return
                }
                do { try await Task.sleep(for: .milliseconds(500)) }
                catch { return }
            }
        }
        return panel
    }

    private struct TrayContent: View {
        let pane: Pane

        var body: some View {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    AppIcon().frame(width: 64, height: 64)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("MacDeck.app").font(.headline)
                        Text("Drag the icon into System Settings.")
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                Text("In **\(pane.rawValue)**, turn on MacDeck. If it’s missing, drag it into the list or use the + button.")
                HStack {
                    Button("Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                    }
                    Spacer()
                    Button("Done") { panel.close() }
                        .buttonStyle(.borderedProminent)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(16)
            .frame(width: 310)
        }
    }

    private struct AppIcon: NSViewRepresentable {
        func makeNSView(context: Context) -> PermissionAppIcon {
            let icon = PermissionAppIcon(frame: .zero)
            icon.image = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
            icon.imageScaling = .scaleProportionallyUpOrDown
            icon.setAccessibilityLabel("Drag MacDeck into System Settings")
            return icon
        }
        func updateNSView(_ view: PermissionAppIcon, context: Context) {}
    }
}

final class PermissionAppIcon: NSImageView, NSDraggingSource {
    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    // NSImageView otherwise tracks the click itself instead of forwarding drag events.
    override func mouseDown(with event: NSEvent) {}

    func draggingItem() -> NSDraggingItem {
        let item = NSDraggingItem(pasteboardWriter: Bundle.main.bundleURL as NSURL)
        item.setDraggingFrame(bounds, contents: image)
        return item
    }

    override func mouseDragged(with event: NSEvent) {
        beginDraggingSession(with: [draggingItem()], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }
}
