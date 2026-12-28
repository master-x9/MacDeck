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
    @State private var isHoveringNewPage = false
    @State private var isSyncing = false
    @State private var showsDevices = false
    @State private var localAddresses: [String] = []
    @State private var showsMarketplace = false
    @State private var showsReleaseNotes = false

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detail
        }
        .navigationSplitViewStyle(.balanced)
        .preferredColorScheme(.dark)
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
        VStack(spacing: 0) {
            // Connection Device Card
            deviceConnectionCard
                .padding(.horizontal, 12)
                .padding(.top, 12)
                .padding(.bottom, 6)

            Button(action: AppUpdates.shared.checkNow) {
                HStack {
                    Label("Check for Updates…", systemImage: "arrow.triangle.2.circlepath")
                    Spacer()
                    Text("v\(AppUpdates.version)").foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }
            .buttonStyle(.plain)
            .font(.caption)
            .padding(.horizontal, 16)

            Button {
                localAddresses = DeckNetworkManager.localAddresses()
                showsDevices = true
            } label: {
                HStack {
                    Label("Devices", systemImage: "iphone.gen3")
                    Spacer()
                    Text("\(network.nearbyPhones.count) nearby").foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.bordered)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .popover(isPresented: $showsDevices, arrowEdge: .trailing) { devicePicker }

            Button {
                showsMarketplace = true
            } label: {
                Label("Marketplace", systemImage: "square.grid.2x2")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain).font(.callout)
            .padding(.horizontal, 16).padding(.vertical, 4)
            .sheet(isPresented: $showsMarketplace) { Marketplace() }

            // Pages List
            List(selection: $store.selectedPageID) {
                // Section 1: User Configured Pages
                Section {
                    ForEach(store.pages) { page in
                        pageRow(page)
                            .tag(page.id)
                    }
                    .onMove { source, destination in
                        store.movePage(from: source, to: destination)
                    }
                } header: {
                    HStack {
                        Text("Pages")
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .foregroundStyle(Color.white.opacity(0.72))
                            .tracking(0.6)

                        Spacer()
                        ProfileMenu()
                        Button {
                            withAnimation(.spring(response: 0.15, dampingFraction: 0.8)) {
                                store.addPage()
                            }
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(Color.accentColor)
                        }
                        .buttonStyle(.plain)
                        .help("Add new page")
                    }
                }

                // Section 2: Dynamic Live Pages
                if store.showRunningAppsPage || store.showBrowserControlPage || store.showOBSPage || store.showDiscordPage {
                    Section {
                        if store.showBrowserControlPage, let bp = store.browserMonitor.browserPage {
                            browserControlRow(bp)
                                .tag(bp.id)
                        }

                        if store.showRunningAppsPage {
                            runningAppsRow(store.runningAppsMonitor.runningAppsPage)
                                .tag(store.runningAppsMonitor.runningAppsPage.id)
                        }

                        if store.showOBSPage, let op = store.obsMonitor.obsPage {
                            obsRow(op)
                                .tag(op.id)
                        }

                        if store.showDiscordPage, let call = DiscordCalls.shared.page {
                            Label(call.name, systemImage: "phone.fill").tag(call.id)
                        }
                        if store.showDiscordPage, let dp = store.discordMonitor.discordPage {
                            discordRow(dp)
                                .tag(dp.id)
                        }
                    } header: {
                        Text("Live pages")
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .foregroundStyle(Color.white.opacity(0.72))
                            .tracking(0.6)
                    }
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
            .frame(minHeight: 140)

            Divider()

            // Sidebar Settings & Security Drawer
            ScrollView { SidebarBottomSection() }
                .frame(maxHeight: 328)
        }
        .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 300)
    }

    // MARK: - Device Connection Card

    private var deviceConnectionCard: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(statusColor.opacity(0.18))
                    .frame(width: 32, height: 32)

                Image(systemName: "iphone")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(statusColor)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(deviceTitle)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Text(statusSubtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if case .connected = network.status {
                Button("Disconnect") { network.disconnectDevice() }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .help("Disconnect the phone. Select the phone from Devices to connect again.")
            }

            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)
                .shadow(color: statusColor.opacity(0.8), radius: 3)
        }
        .padding(10)
        .proCard(cornerRadius: 12, shadowRadius: 4, shadowY: 2)
    }

    private var statusColor: Color {
        switch network.status {
        case .disconnected: return .red
        case .waiting: return .orange
        case .connected: return .green
        }
    }

    private var deviceTitle: String {
        switch network.status {
        case .connected(let deviceName): return deviceName
        default: return "Phone connection"
        }
    }

    private var statusSubtitle: String {
        switch network.status {
        case .disconnected: return "Service offline"
        case .waiting: return "Waiting for connection…"
        case .connected: return "Connected"
        }
    }

    // MARK: - Page Row

    private func pageRow(_ page: DeckPage) -> some View {
        HStack(spacing: 8) {
            if editingPageID == page.id {
                TextField("Page name", text: $editingPageName, onCommit: {
                    store.renamePage(page.id, to: editingPageName)
                    editingPageID = nil
                })
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12))
            } else {
                // 2×5 Mini Dot Matrix Preview
                miniDotMatrix(for: page)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(page.name)
                        .foregroundStyle(Color.white)
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1)
                        if !page.triggerBundleIDs.isEmpty {
                            Image(systemName: "bolt.badge.app.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(Color.accentColor)
                                .help("Auto-opens when a linked app launches")
                        }
                    }

                    Text(keyCount(page))
                        .font(.system(size: 10))
                        .foregroundStyle(Color.white.opacity(0.68))
                }

                Spacer()
            }
        }
        .padding(.vertical, 2)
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

    private func runningAppsRow(_ page: DeckPage) -> some View {
        HStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(Color.green.opacity(0.18))
                    .frame(width: 24, height: 24)

                Image(systemName: "app.badge.checkmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.green)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("Running Apps")
                    .font(.system(size: 12, weight: .medium))
                let appCount = page.tiles.compactMap({ $0 }).count
                Text("\(appCount) apps active")
                    .font(.system(size: 10))
                    .foregroundStyle(Color.white.opacity(0.68))
            }

            Spacer()
        }
        .padding(.vertical, 2)
    }

    private func browserControlRow(_ page: DeckPage) -> some View {
        HStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(Color.blue.opacity(0.18))
                    .frame(width: 24, height: 24)

                Image(systemName: "safari")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.blue)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(page.name)
                    .font(.system(size: 12, weight: .medium))
                Text("Browser stream")
                    .font(.system(size: 10))
                    .foregroundStyle(Color.white.opacity(0.68))
            }

            Spacer()
        }
        .padding(.vertical, 2)
    }

    private func obsRow(_ page: DeckPage) -> some View {
        HStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(Color.red.opacity(0.18))
                    .frame(width: 24, height: 24)

                Image(systemName: "record.circle")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.red)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("OBS")
                    .font(.system(size: 12, weight: .medium))
                Text(store.obsMonitor.isRecording ? "Recording" : (store.obsMonitor.isStreaming ? "Streaming" : "Connected"))
                    .font(.system(size: 10))
                    .foregroundStyle(Color.white.opacity(0.68))
            }

            Spacer()
        }
        .padding(.vertical, 2)
    }

    private func discordRow(_ page: DeckPage) -> some View {
        HStack(spacing: 8) {
            ZStack {
                Circle()
                    .fill(Color.indigo.opacity(0.18))
                    .frame(width: 24, height: 24)

                Image(systemName: "bubble.left.and.bubble.right.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.indigo)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("Discord")
                    .font(.system(size: 12, weight: .medium))
                let pinnedCount = store.discordMonitor.pinnedChannels.count
                Text("\(pinnedCount) pinned")
                    .font(.system(size: 10))
                    .foregroundStyle(Color.white.opacity(0.68))
            }

            Spacer()
        }
        .padding(.vertical, 2)
    }

    private func keyCount(_ page: DeckPage) -> String {
        let visible = store.gridRows * 5
        let count = page.tiles.prefix(visible).compactMap { $0 }.count
        let hidden = page.tiles.dropFirst(visible).compactMap { $0 }.count
        let capacity = page.cells(rows: store.gridRows).count
        return "\(count) of \(capacity) keys" + (hidden > 0 ? " · \(hidden) hidden" : "")
    }

    private func miniDotMatrix(for page: DeckPage) -> some View {
        let columns = Array(repeating: GridItem(.fixed(3), spacing: 2), count: 5)
        let empty = Set(page.cells(rows: store.gridRows).filter { page.tiles[$0.id] == nil }.map(\.id))
        return LazyVGrid(columns: columns, spacing: 2) {
            ForEach(0..<(store.gridRows * 5), id: \.self) { i in
                Circle()
                    .fill(empty.contains(i) ? Color.white.opacity(0.18) : Color.accentColor)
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
                Label("Connected to \(deviceName)", systemImage: "checkmark.circle.fill")
                Divider()
            }
            if network.nearbyPhones.isEmpty {
                Text("Open MacDeck on a phone on the same Wi-Fi and choose this computer.")
                    .foregroundStyle(.secondary)
                if !localAddresses.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Can’t find this Mac? Tap Connect by IP on the phone.").font(.caption)
                        Text(localAddresses.joined(separator: " · ")).monospacedDigit().textSelection(.enabled)
                    }
                }
            } else {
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
            if network.pairingPhoneID != nil {
                Divider()
                if let code = network.pairingCode {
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
        ZStack {
            // Subtle dark titanium canvas gradient
            LinearGradient(
                colors: [Color(white: 0.11), Color(white: 0.07)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                // Top Toolbar Bar
                topToolbarBar

                // Accessibility Alert Banner
                if showAccessibilityBanner {
                    accessibilityBanner
                        .padding(.horizontal, 20)
                        .padding(.top, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }

                if let message = store.saveError ?? network.actionError {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange).font(.callout).padding(.top, 8)
                }
                if let page = store.activePage {
                    GeometryReader { geometry in
                        let editing = !isLivePage && !runMode
                        let idealHeight = CGFloat(store.gridRows * 106 + 66)
                        let deckHeight = editing ? min(idealHeight, max(210, geometry.size.height - 224)) : geometry.size.height - 28
                        VStack(spacing: 12) {
                            PhoneFrameGridView(selectedSlot: $selectedSlot, runMode: !editing, editor: $editor)
                                .frame(height: deckHeight)
                            if editing {
                                let firstEmpty = page.firstOpenSlot(rows: store.gridRows)
                                TileLibraryView(selectedSlot: Binding(
                                    get: { selectedSlot ?? firstEmpty },
                                    set: { selectedSlot = $0 }
                                ), editor: $editor)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .padding(.horizontal, 18)
                                .padding(.bottom, 12)
                            }
                        }
                        .padding(.top, 12)
                    }
                } else {
                    ContentUnavailableView(
                        "No Page Selected",
                        systemImage: "square.grid.2x2",
                        description: Text("Select a page from the sidebar or click + to create one.")
                    )
                }
                Text("Made With ❤️ in India")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.bottom, 10)
            }
        }
    }

    private var isLivePage: Bool {
        store.activePageIndex == nil
    }

    // MARK: - Top Toolbar Bar

    private var topToolbarBar: some View {
        HStack(spacing: 12) {
            if let activePage = store.activePage {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(activePage.name)
                            .font(.system(size: 16, weight: .bold))
                            .lineLimit(1)
                            .foregroundStyle(.primary)

                        if !isLivePage {
                            Button {
                                editingPageName = activePage.name
                                editingPageID = activePage.id
                            } label: {
                                Image(systemName: "pencil")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Text(isLivePage ? "Live controls" : runMode ? "Click a key to run it" :
                        selectedSlot.map { "Choose an action for key \($0 + 1)" } ??
                        (activePage.firstOpenSlot(rows: store.gridRows) != nil
                            ? keyCount(activePage) : "Layout full · Drag to replace a key"))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }

            Spacer()

            Picker("Mode", selection: isLivePage ? .constant(true) : $runMode) {
                Text("Edit").tag(false)
                Text("Run").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 116)
            .disabled(isLivePage)

            StatusPillView(status: network.status).frame(maxWidth: 145)

            // Sync to Phone Button
            Button {
                isSyncing = true
                network.syncToPhone()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    isSyncing = false
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .rotationEffect(isSyncing ? .degrees(360) : .degrees(0))
                        .animation(isSyncing ? .linear(duration: 0.6).repeatCount(1, autoreverses: false) : .default, value: isSyncing)

                    Text("Sync to Phone")
                        .font(.system(size: 12, weight: .medium))
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(!network.isConnected)
            .tint(Color.accentColor)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .background(
            Color.black.opacity(0.2)
                .background(.ultraThinMaterial)
        )
        .overlay(
            Divider(),
            alignment: .bottom
        )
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
