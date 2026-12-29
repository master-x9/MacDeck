//
//  ContentView.swift
//  MacDeck (macOS Host)
//
//  Root view: Professional NavigationSplitView with custom page manager sidebar,
//  live deck hardware canvas, tactile 2×5 slot grid, and integrated Tile Library drawer.
//

import SwiftUI
import Combine
import AppKit
import CoreImage.CIFilterBuiltins
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject var store: PageStore
    @EnvironmentObject var network: DeckNetworkManager

    // MARK: - Local State

    @State private var showAccessibilityBanner = false
    @State private var runMode = false
    @State private var deletingPage: DeckPage?
    @State private var selectedSlot: Int? = nil
    @State private var editor: KeyEditorRequest?
    @State private var editingPageID: UUID? = nil
    @State private var editingPageName: String = ""
    @State private var showsSettings = false
    @State private var showsDevices = false
    @State private var localAddresses: [String] = []
    @State private var showsMarketplace = false
    @State private var showsReleaseNotes = false
    @FocusState private var sidebarFocused: Bool

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detail
        }
        .navigationSplitViewStyle(.balanced)
        .preferredColorScheme(.dark)
        .tint(.accentColor)
        .defaultFocus($sidebarFocused, true, priority: .userInitiated)
        .alert("Rename page", isPresented: Binding(get: { editingPageID != nil }, set: { if !$0 { editingPageID = nil } }),
               presenting: editingPageID) { id in
            TextField("Page name", text: $editingPageName)
            Button("Cancel", role: .cancel) {}
            Button("Rename") { store.renamePage(id, to: editingPageName) }
                .disabled(editingPageName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .sheet(isPresented: $showsReleaseNotes, onDismiss: AppUpdates.shared.markReleaseNotesSeen) {
            VStack(alignment: .leading, spacing: 16) {
                Text("What’s new in MacDeck \(AppUpdates.version)").font(.title2.bold())
                Text(AppUpdates.releaseNotes)
                Button("Done") { showsReleaseNotes = false }
                    .keyboardShortcut(.defaultAction)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .padding(24)
            .frame(width: 420)
        }
        .frame(minWidth: 860, minHeight: 620)
        .onReceive(NotificationCenter.default.publisher(for: .phoneDeckNeedsAccessibility)) { _ in
            withAnimation(.spring(response: 0.15, dampingFraction: 0.8)) {
                showAccessibilityBanner = true
            }
        }
        .alert("Delete page?", isPresented: Binding(get: { deletingPage != nil }, set: { if !$0 { deletingPage = nil } }),
               presenting: deletingPage) { page in
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) { store.deletePage(page.id) }
        } message: { page in
            Text("This removes “\(page.name)” and all keys that link to it.")
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if SystemActionEngine.shared.refreshAccessibilityPermission(prompt: false) {
                withAnimation(.spring(response: 0.15, dampingFraction: 0.8)) {
                    showAccessibilityBanner = false
                }
            }
        }
        .onAppear {
            showsReleaseNotes = AppUpdates.shared.shouldShowReleaseNotes
            _ = SystemActionEngine.shared.refreshAccessibilityPermission(prompt: false)
            if SystemActionEngine.shared.hasAccessibilityPermission {
                showAccessibilityBanner = false
            }
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        let live = store.allPages.filter { $0.pageNumber <= 0 && $0.hasKeys(rows: store.gridRows) }
        return VStack(spacing: 0) {
            Button {
                localAddresses = DeckNetworkManager.localAddresses()
                showsDevices = true
            } label: {
                StatusPillView(status: network.status, nearby: network.nearbyPhones.count)
            }
            .buttonStyle(.plain)
            .help("Devices · Pair, switch or disconnect a phone")
            .accessibilityLabel("Devices")
            .popover(isPresented: $showsDevices, arrowEdge: .trailing) { devicePicker }
            .padding(.horizontal, 12).padding(.vertical, 14)

            HStack(spacing: 10) {
                Text("Pages").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                ProfileMenu()
                Button {
                    store.addPage()
                    runMode = false
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .semibold)).frame(width: 20, height: 22)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .help("Add a page")
                .accessibilityLabel("Add a page")
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 5)

            List(selection: $store.selectedPageID) {
                ForEach(store.pages) { page in
                    pageRow(page).tag(page.id)
                        .listRowBackground(selectionBackground(for: page))
                }
                .onMove { store.movePage(from: $0, to: $1) }
                if !live.isEmpty {
                    Section("Live pages") {
                        ForEach(live) { page in
                            HStack(spacing: 10) {
                                Image(systemName: liveSymbol(page.id)).foregroundStyle(.secondary).frame(width: 28)
                                Text(page.name).lineLimit(1)
                                Spacer()
                                phoneIndicator(page)
                            }
                            .padding(.vertical, 6)
                            .help(liveStatus(page))
                            .tag(page.id)
                            .listRowBackground(selectionBackground(for: page))
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .focused($sidebarFocused)
            .scrollContentBackground(.hidden)

            Divider().padding(.horizontal, 14)
            VStack(alignment: .leading, spacing: 4) {
                Button { showsMarketplace = true } label: {
                    Label("Marketplace", systemImage: "square.grid.2x2")
                        .frame(maxWidth: .infinity, alignment: .leading).padding(8).contentShape(Rectangle())
                }
                .sheet(isPresented: $showsMarketplace) { Marketplace() }
                Button { showsSettings = true } label: {
                    Label("Settings", systemImage: "gearshape")
                        .frame(maxWidth: .infinity, alignment: .leading).padding(8).contentShape(Rectangle())
                }
                .keyboardShortcut(",")
                .sheet(isPresented: $showsSettings) {
                    VStack(spacing: 0) {
                        HStack {
                            Text("Settings").font(.title2.bold())
                            Spacer()
                            Button("Done") { showsSettings = false }.keyboardShortcut(.defaultAction)
                        }
                        .padding(20)
                        Divider()
                        ScrollView { SidebarBottomSection() }
                    }
                    .frame(width: 446, height: 560)
                }
            }
            .buttonStyle(.plain).font(.body).padding(12)
        }
        .background(Color(white: 0.072).ignoresSafeArea())
        .navigationSplitViewColumnWidth(min: 198, ideal: 218, max: 280)
    }

    private func selectionBackground(for page: DeckPage) -> some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous)
            .fill(page.id == store.selectedPageID ? Color.accentColor.opacity(0.72) : .clear)
            .padding(.horizontal, 10).padding(.vertical, 1)
    }

    @ViewBuilder
    private func phoneIndicator(_ page: DeckPage) -> some View {
        if network.phonePageID == page.id {
            Image(systemName: "iphone.gen3")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(page.id == store.selectedPageID ? Color.white : .green)
                .help("Showing on phone")
                .accessibilityLabel("Showing on phone")
        }
    }

    private func liveSymbol(_ id: UUID) -> String {
        if store.streamDeck.pages.contains(where: { $0.id == id }) { return "square.grid.3x3" }
        return switch id {
        case BrowserMonitor.browserPageID: "safari"
        case RunningAppsMonitor.runningAppsPageID: "app.badge.checkmark"
        case OBSControlManager.obsPageID: "record.circle"
        case DiscordCalls.pageID: "phone.fill"
        default: "bubble.left.and.bubble.right"
        }
    }

    private func liveStatus(_ page: DeckPage) -> String {
        switch page.id {
        case RunningAppsMonitor.runningAppsPageID: "\(page.tiles.compactMap { $0 }.count) apps active"
        case OBSControlManager.obsPageID: store.obsMonitor.isRecording ? "Recording" : (store.obsMonitor.isStreaming ? "Streaming" : "Connected")
        case DiscordControlManager.discordPageID: "\(store.discordMonitor.pinnedChannels.count) pinned"
        default: page.name
        }
    }

    private func pageRow(_ page: DeckPage) -> some View {
        let rows = network.phoneRows ?? store.gridRows
        return HStack(spacing: 10) {
            miniDotMatrix(for: page)
            Text(page.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
            if !page.triggerBundleIDs.isEmpty {
                Image(systemName: "bolt.fill").font(.caption).foregroundStyle(.secondary)
                    .help("Auto-opens when a linked app launches")
            }
            Spacer(minLength: 0)
            if !page.hasKeys(rows: rows) {
                Text("Draft").font(.caption).foregroundStyle(.secondary)
                    .help("Add a key in the first \(rows * 5) slots to show this page on the phone.")
            } else {
                phoneIndicator(page)
            }
        }
        .help(keyCount(page))
        .padding(.vertical, 7)
        .contextMenu {
            Button("Rename Page") {
                editingPageName = page.name
                editingPageID = page.id
            }

            Button("Duplicate Page") { store.duplicatePage(page) }

            Button(page.triggerBundleIDs.isEmpty ? "Auto-Open for App…" : "Change Auto-Open App…") {
                chooseTriggerApp(forPage: page.id)
            }

            if !page.triggerBundleIDs.isEmpty {
                Button("Remove Auto-Open", role: .destructive) {
                    store.setTriggerBundleIDs([], forPage: page.id)
                }
            }

            Divider()

            Button("Delete Page", role: .destructive) { deletingPage = page }
            .disabled(store.pages.count <= 1)
        }
    }

    /// Lets the user pick any installed app via the standard system open
    /// panel — simpler and more reliable than hand-building a picker over
    /// NSWorkspace's running-apps list, and works for apps that aren't
    /// currently running yet.
    private func chooseTriggerApp(forPage pageID: UUID) {
        let panel = NSOpenPanel()
        panel.title = "Choose an App"
        panel.message = "MacDeck will switch to this page whenever the chosen app opens."
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false

        guard panel.runModal() == .OK, let url = panel.url,
              let bundleID = Bundle(url: url)?.bundleIdentifier else { return }
        store.setTriggerBundleIDs([bundleID], forPage: pageID)
    }

    private func keyCount(_ page: DeckPage) -> String {
        let visible = store.gridRows * DeckPage.columns
        let count = page.tiles.prefix(visible).compactMap { $0 }.count
        let hidden = page.tiles.dropFirst(visible).compactMap { $0 }.count
        let capacity = page.cells(rows: store.gridRows).count
        return "\(count) of \(capacity) keys" + (hidden > 0 ? " · \(hidden) more" : "")
    }

    private func miniDotMatrix(for page: DeckPage) -> some View {
        let columns = Array(repeating: GridItem(.fixed(3), spacing: 2), count: DeckPage.columns)
        let empty = Set(page.cells(rows: store.gridRows).filter { page.tiles[$0.id] == nil }.map(\.id))
        return LazyVGrid(columns: columns, spacing: 2) {
            ForEach(0..<(store.gridRows * columns.count), id: \.self) { i in
                RoundedRectangle(cornerRadius: 0.8)
                    .fill(empty.contains(i) ? Color.white.opacity(0.17) : Color.accentColor)
                    .frame(width: 3, height: 3)
            }
        }
        .frame(width: 24, height: CGFloat(store.gridRows * 5))
        .padding(4)
        .background(
            RoundedRectangle(cornerRadius: 4, style: .continuous)
                .fill(Color.black.opacity(0.3))
        )
    }

    private func pairingQR(_ code: String) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(("MACDECK:2:" + code.filter { !$0.isWhitespace }).utf8)
        guard let image = filter.outputImage else { return nil }
        return CIContext().createCGImage(image, from: image.extent)
    }

    private var devicePicker: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Devices").font(.headline)
            if case let .connected(deviceName) = network.status {
                HStack {
                    Label(deviceName, systemImage: "checkmark.circle.fill").foregroundStyle(.mint).lineLimit(1)
                    Spacer()
                    Button("Disconnect") { network.disconnectDevice() }
                        .help("Select your phone again in Devices to reconnect.")
                }
                Divider()
            }
            if network.nearbyPhones.isEmpty && !network.isConnected {
                Text("Open MacDeck on a phone on the same Wi-Fi and choose this computer.")
                    .foregroundStyle(.secondary)
                if !localAddresses.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Can’t find this Mac? Tap Connect by IP on the phone.").font(.caption)
                        Text(localAddresses.joined(separator: " · ")).monospacedDigit().textSelection(.enabled)
                    }
                }
            } else if !network.nearbyPhones.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(network.nearbyPhones) { phone in
                            HStack(spacing: 12) {
                                VStack(alignment: .leading) {
                                    Text(phone.name).lineLimit(1)
                                    Text(phone.address).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button(phone.trusted ? "Connect" : "Pair") { network.selectPhone(phone.id) }
                                if phone.trusted {
                                    Menu {
                                        Button("Pair again") { network.selectPhone(phone.id, pairAgain: true) }
                                    } label: {
                                        Image(systemName: "ellipsis").accessibilityLabel("More pairing options")
                                    }
                                    .menuStyle(.borderlessButton)
                                    .fixedSize()
                                }
                            }
                            .disabled(phone.id == network.pairingPhoneID)
                        }
                    }
                }
                .frame(maxHeight: 200)
            }
            if let id = network.pairingPhoneID {
                Divider()
                if let digits = network.comparisonDigits {
                    VStack(spacing: 12) {
                        Text("Do the codes match?").font(.headline)
                        Text(digits).font(.system(size: 38, weight: .semibold, design: .rounded))
                            .monospacedDigit().tracking(4).accessibilityLabel(digits.map(String.init).joined(separator: " "))
                        if network.computerConfirmed {
                            Text("Confirm on the other device.").foregroundStyle(.secondary)
                        } else {
                            Text("Check all six digits on both screens.").foregroundStyle(.secondary)
                            Button("Codes match") { network.confirmPairing(id, digits: digits) }
                                .buttonStyle(.borderedProminent).controlSize(.large)
                        }
                    }.frame(maxWidth: .infinity)
                } else if let code = network.pairingCode {
                    if let image = pairingQR(code) {
                        Text("Tap Scan QR on the selected phone.")
                        Image(decorative: image, scale: 1)
                            .interpolation(.none).resizable().frame(width: 150, height: 150)
                            .padding(24).background(.white)
                    }
                    DisclosureGroup("Manual pairing code") {
                        Text(code).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                    }
                } else {
                    Text("Verifying the phone…").foregroundStyle(.secondary)
                }
                Button("Cancel pairing") { network.cancelPairing() }
            }
        }
        .padding(16)
        .frame(width: 330)
    }

    // MARK: - Detail Canvas View

    private var detail: some View {
        VStack(spacing: 0) {
            if showAccessibilityBanner {
                accessibilityBanner.padding(.horizontal, 20).padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if let message = store.saveError ?? network.actionError {
                Label(message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).font(.callout).padding(.horizontal, 16).padding(.top, 8)
            }
            if let page = store.activePage {
                let editing = !isLivePage && !runMode
                header(page)
                GeometryReader { geometry in
                    let height = geometry.size.height
                    let library = editing ? min(326, max(180, height * (store.gridRows == 2 ? 0.44 : 0.36))) : 0
                    VStack(spacing: 0) {
                        PhoneFrameGridView(selectedSlot: $selectedSlot, runMode: !editing, editor: $editor)
                            .frame(maxHeight: .infinity)
                            .padding(.vertical, 14)
                        if editing {
                            let first = page.firstOpenSlot(rows: store.gridRows)
                            TileLibraryView(selectedSlot: Binding(
                                get: { selectedSlot ?? first },
                                set: { selectedSlot = $0 }
                            ), editor: $editor)
                            .padding(.horizontal, 16).padding(.bottom, 12)
                            .frame(height: library)
                        }
                    }
                    .frame(width: geometry.size.width, height: height)
                }
            } else {
                ContentUnavailableView("Choose a page", systemImage: "square.grid.2x2",
                    description: Text("Select a page in the sidebar or click + to create one."))
            }
        }
        .background(LinearGradient(colors: [Color(white: 0.115), Color(white: 0.068)],
                                   startPoint: .top, endPoint: .bottom))
    }

    private var isLivePage: Bool { store.activePageIndex == nil }

    private func header(_ page: DeckPage) -> some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    Menu {
                        ForEach(store.allPages) { item in
                            Button(item.name) { store.selectedPageID = item.id }
                        }
                    } label: {
                        HStack(spacing: 7) {
                            Text(page.name).font(.system(size: 22, weight: .semibold)).lineLimit(1)
                            Image(systemName: "chevron.down").font(.caption.bold()).foregroundStyle(.secondary)
                        }
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                    .help("Choose a page to edit")
                    if !isLivePage {
                        Button {
                            editingPageName = page.name
                            editingPageID = page.id
                        } label: {
                            Image(systemName: "pencil").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain).accessibilityLabel("Rename page").help("Rename page")
                    }
                }
                Text(isLivePage ? liveStatus(page) : keyCount(page))
                    .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if !isLivePage {
                Picker("Mode", selection: $runMode) {
                    Text("Edit").tag(false)
                    Text("Run").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 120)
            }

            Button(action: network.syncToPhone) {
                Label("Show on Phone", systemImage: "iphone.gen3")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.vertical, 3).padding(.horizontal, 4)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!network.canShowOnPhone(page))
            .help(!network.isConnected ? "Connect a phone in Devices." :
                network.canShowOnPhone(page) ? "Switch the phone to this page." : "Add a key that fits the phone layout.")
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 11)
        .background(Color(white: 0.12))
        .overlay(alignment: .bottom) { Divider() }
    }

    // MARK: - Accessibility Banner

    private var accessibilityBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .font(.title3)

            VStack(alignment: .leading, spacing: 2) {
                Text("Accessibility Permission Required")
                    .font(.system(size: 12, weight: .bold))
                Text("MacDeck needs Accessibility access to trigger brightness, volume, and media keys.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Spacer()

            Button("Open System Settings") {
                SystemActionEngine.shared.refreshAccessibilityPermission(prompt: true)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)

            Button {
                withAnimation(.spring(response: 0.15, dampingFraction: 0.8)) {
                    showAccessibilityBanner = false
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .proCard(cornerRadius: 12, strokeColor: Color.orange.opacity(0.5))
    }
}
