//
//  LibraryTabs.swift
//  MacDeck (macOS Host)
//
//  Tile library picker for controls, tools, apps, shortcuts, websites and setup.
//  Each tab provides a grid of draggable items with authentic Mac keycap styling,
//  live search, click-to-assign, rich website favicons, custom website management,
//  and full drag-and-drop support.
//

import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Combine

// MARK: - Favicon Loader & Cache

enum WebsiteIconLoader {
    private static var cache = [String: Data]()
    private static let lock = NSLock()

    static func cachedIconData(for urlString: String) -> Data? {
        guard let domainName = domain(from: urlString) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return cache[domainName]
    }

    static func iconData(for urlString: String) async -> Data? {
        guard let domainName = domain(from: urlString) else { return nil }

        if let cached = cachedIconData(for: urlString) { return cached }

        // Fetch high-res favicon from Google S2 Favicon API
        guard let encodedDomain = domainName.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let faviconURL = URL(string: "https://www.google.com/s2/favicons?domain=\(encodedDomain)&sz=128") else {
            return nil
        }

        do {
            var request = URLRequest(url: faviconURL)
            request.timeoutInterval = 2.5
            let (data, _) = try await URLSession.shared.data(for: request)
            if let image = NSImage(data: data), image.size.width > 0 {
                let finalData = compositeFavicon(image: image) ?? image.pngData(size: CGSize(width: 128, height: 128))
                if let finalData {
                    lock.withLock { cache[domainName] = finalData }
                }
                return finalData
            }
            return nil
        } catch {
            return nil
        }
    }

    private static func compositeFavicon(image: NSImage, size: CGSize = CGSize(width: 128, height: 128)) -> Data? {
        let canvas = NSImage(size: size, flipped: false) { rect in
            let path = NSBezierPath(roundedRect: rect, xRadius: size.width * 0.22, yRadius: size.height * 0.22)
            NSColor(calibratedWhite: 0.14, alpha: 1.0).setFill()
            path.fill()

            let inset: CGFloat = size.width * 0.16
            let drawRect = rect.insetBy(dx: inset, dy: inset)
            image.draw(in: drawRect)
            return true
        }
        return canvas.pngData(size: size)
    }

    static func domain(from urlString: String) -> String? {
        var normalized = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        if !normalized.lowercased().hasPrefix("http://") && !normalized.lowercased().hasPrefix("https://") {
            normalized = "https://\(normalized)"
        }
        return URL(string: normalized)?.host
    }
}

// MARK: - Custom Websites Store

struct CustomWebsiteItem: Identifiable, Codable, Hashable {
    var id: String { url }
    var name: String
    var url: String
}

@MainActor
final class CustomWebsitesStore: ObservableObject {
    static let shared = CustomWebsitesStore()

    @Published var customSites: [CustomWebsiteItem] = []

    private let storageKey = "macdeck.customWebsites"

    private init() {
        load()
    }

    func add(name: String, url: String) {
        var normalized = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return }
        if !normalized.lowercased().hasPrefix("http://") && !normalized.lowercased().hasPrefix("https://") {
            normalized = "https://\(normalized)"
        }

        var finalName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if finalName.isEmpty {
            let host = URL(string: normalized)?.host ?? normalized
            finalName = host.replacingOccurrences(of: "www.", with: "")
            if let dotIndex = finalName.firstIndex(of: ".") {
                finalName = String(finalName[..<dotIndex]).capitalized
            } else {
                finalName = finalName.capitalized
            }
        }

        customSites.removeAll { $0.url.lowercased() == normalized.lowercased() }
        customSites.insert(CustomWebsiteItem(name: finalName, url: normalized), at: 0)
        save()

        // Pre-fetch favicon in background
        Task {
            _ = await WebsiteIconLoader.iconData(for: normalized)
        }
    }

    func remove(url: String) {
        customSites.removeAll { $0.url.lowercased() == url.lowercased() }
        save()
    }

    private func load() {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode([CustomWebsiteItem].self, from: data) {
            self.customSites = decoded
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(customSites) {
            UserDefaults.standard.set(data, forKey: storageKey)
        }
    }
}

// MARK: - Apps Cache

@MainActor
final class AppsCache: ObservableObject {
    static let shared = AppsCache()

    @Published var apps: [(bundleID: String, name: String, icon: NSImage)] = []
    @Published var isLoading = false
    var loadError: String? = nil

    private init() {}

    func loadIfNeeded() {
        guard apps.isEmpty, !isLoading else { return }
        isLoading = true
        loadError = nil

        let engine = SystemActionEngine.shared
        Task.detached(priority: .userInitiated) {
            let discovered = engine.discoverInstalledApps()
            await MainActor.run {
                self.apps = discovered
                self.isLoading = false
            }
        }
    }

    func filtered(searchText: String) -> [(bundleID: String, name: String, icon: NSImage)] {
        guard !searchText.isEmpty else { return apps }
        return apps.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
    }
}

// MARK: - Shortcuts Cache

@MainActor
final class ShortcutsCache: ObservableObject {
    static let shared = ShortcutsCache()

    @Published var shortcuts: [String] = []
    @Published var isLoading = false
    var loadError: String? = nil

    private init() {}

    func loadIfNeeded() {
        guard shortcuts.isEmpty, !isLoading else { return }
        DispatchQueue.main.async { self.isLoading = true }
        loadError = nil

        DispatchQueue.global(qos: .userInitiated).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/shortcuts")
            process.arguments = ["list"]
            let pipe = Pipe()
            process.standardOutput = pipe
            do {
                try process.run()
                process.waitUntilExit()
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                let output = String(data: data, encoding: .utf8) ?? ""
                let names = output
                    .split(separator: "\n")
                    .map { String($0).trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
                DispatchQueue.main.async {
                    self.shortcuts = names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
                    self.isLoading = false
                }
            } catch {
                DispatchQueue.main.async {
                    self.loadError = "Failed to load shortcuts: \(error.localizedDescription)"
                    self.isLoading = false
                }
            }
        }
    }

    func filtered(searchText: String) -> [String] {
        guard !searchText.isEmpty else { return shortcuts }
        return shortcuts.filter { $0.localizedCaseInsensitiveContains(searchText) }
    }
}

// MARK: - Main Tile Library View

struct TileLibraryView: View {
    @EnvironmentObject var store: PageStore

    @Binding var selectedSlot: Int?
    @Binding var editor: KeyEditorRequest?

    @State private var selectedTab: Int = 1 // Defaults to Controls tab
    @State private var searchText: String = ""
    @FocusState private var isSearchFocused: Bool

    private var categories: some View {
        Picker("Action library", selection: $selectedTab) {
            Text("Controls").tag(1)
            Text("Tools").tag(5)
            Text("Apps").tag(0)
            Text("Shortcuts").tag(2)
            Text("Websites").tag(3)
            Text("Setup").tag(4)
        }.labelsHidden()
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                ViewThatFits(in: .horizontal) {
                    categories.pickerStyle(.segmented).fixedSize()
                    categories.pickerStyle(.segmented).controlSize(.small).fixedSize()
                    categories.pickerStyle(.menu).frame(width: 135)
                }
                .onChange(of: selectedTab) { _, _ in searchText = "" }

                Spacer(minLength: 0)
                if selectedTab != 4 {
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Search", text: $searchText)
                            .accessibilityLabel("Search actions")
                            .textFieldStyle(.plain)
                            .focused($isSearchFocused)
                        if !searchText.isEmpty {
                            Button { searchText = "" } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain).accessibilityLabel("Clear search")
                        }
                    }
                    .font(.system(size: 12))
                    .padding(.horizontal, 9).frame(minWidth: 84, maxWidth: 190, minHeight: 27)
                    .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(isSearchFocused ? Color.accentColor : .clear))
                }
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            Divider()

            // Tab Content
            Group {
                switch selectedTab {
                case 1:
                    ControlsLibraryGrid(selectedSlot: $selectedSlot, searchText: searchText)
                case 0:
                    AppsLibraryGrid(selectedSlot: $selectedSlot, searchText: searchText)
                case 2:
                    ShortcutsLibraryGrid(selectedSlot: $selectedSlot, searchText: searchText)
                case 3:
                    WebsitesLibraryGrid(selectedSlot: $selectedSlot, searchText: searchText)
                case 5:
                    tools
                case 4:
                    SetupLibraryGrid(selectedSlot: $selectedSlot)
                default:
                    EmptyView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color(white: 0.092))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.07)))
    }

    private var tools: some View {
        let kinds: [DeckTool.Kind?] = [nil] + DeckTool.Kind.allCases.map(Optional.some)
        return ScrollView {
            LazyVGrid(columns: libraryColumns, spacing: 8) {
                ForEach(kinds, id: \.self) { kind in
                    let title = kind?.title ?? "Multi Action"
                    if searchText.isEmpty || title.localizedCaseInsensitiveContains(searchText) {
                        LibraryAction(title: title, icon: Image(systemName: kind?.symbol ?? "square.stack.3d.up"),
                                      slotIndex: selectedSlot) {
                            if let slot = selectedSlot { editor = KeyEditorRequest(slot: slot, kind: kind) }
                        }
                        .onDrag {
                            DragTilePayload(kind: kind == nil ? .multiAction : .tool, bundleID: nil, appName: nil,
                                            control: nil, url: nil, websiteName: nil, shortcutName: nil, tool: kind).itemProvider
                        }
                    }
                }
            }.padding(.horizontal, 22).padding(.vertical, 12)
        }
    }
}

private let libraryColumns = [GridItem(.adaptive(minimum: 150), spacing: 10)]

private struct LibraryAction: View {
    let title: String
    let icon: Image
    var tint: Color = .white
    let slotIndex: Int?
    let onSelect: () -> Void
    @State private var hovered = false
    @State private var showFullLayout = false

    var body: some View {
        Button {
            if slotIndex == nil { showFullLayout = true }
            else { onSelect() }
        } label: {
            HStack(spacing: 9) {
                icon.resizable().scaledToFit()
                    .frame(width: 20, height: 20).foregroundStyle(tint)
                Text(title).font(.system(size: 12, weight: .medium))
                    .lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, minHeight: 39)
            .background(.white.opacity(hovered ? 0.1 : 0.038), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(.white.opacity(hovered ? 0.18 : 0.065)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(slotIndex.map { "Add \(title) to key \($0 + 1), or drag onto a key" } ?? "Drag \(title) onto a key to replace it")
        .alert("This layout is full", isPresented: $showFullLayout) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Drag \(title) onto a key to replace it, or add a page with the + button.")
        }
    }
}

struct ControlsLibraryGrid: View {
    @EnvironmentObject var store: PageStore

    @Binding var selectedSlot: Int?

    let searchText: String
    private var controls: [SystemControlAction] {
        SystemControlAction.allCases.filter {
            $0 != .unlockMac && (searchText.isEmpty || $0.displayName.localizedCaseInsensitiveContains(searchText) ||
                $0.rawValue.localizedCaseInsensitiveContains(searchText))
        }
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 143), spacing: 9)], spacing: 8) {
                ForEach(controls, id: \.self) { control in
                    LibraryAction(
                        title: control.displayName, icon: Image(systemName: control.keySymbol),
                        slotIndex: selectedSlot,
                        onSelect: {
                            if let slot = selectedSlot {
                                let tile = DeckTile(slotIndex: slot, tileType: .systemControl(action: control))
                                store.assignTile(tile, toSlot: slot)
                                selectedSlot = nil
                            }
                        }
                    )
                    .onDrag {
                        let payload = DragTilePayload(
                            kind: .control,
                            bundleID: nil,
                            appName: nil,
                            control: control,
                            url: nil,
                            websiteName: nil,
                            shortcutName: nil
                        )
                        return payload.itemProvider
                    }
                }
            }
            .padding(.horizontal, 22).padding(.vertical, 12)
        }
        .overlay {
            if controls.isEmpty { Text("No matching controls").foregroundStyle(.secondary) }
        }
    }
}

// MARK: - Apps Tab

struct AppsLibraryGrid: View {
    @EnvironmentObject var store: PageStore

    @Binding var selectedSlot: Int?
    let searchText: String

    @StateObject private var cache = AppsCache.shared

    var body: some View {
        VStack(spacing: 0) {
            if cache.isLoading {
                VStack(spacing: 8) {
                    ProgressView()
                    Text("Scanning /Applications…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = cache.loadError {
                ContentUnavailableView("Error", systemImage: "exclamationmark.triangle", description: Text(error))
            } else {
                let apps = cache.filtered(searchText: searchText)
                if apps.isEmpty {
                    ContentUnavailableView(
                        searchText.isEmpty ? "No apps found" : "No matches",
                        systemImage: searchText.isEmpty ? "square.grid.2x2" : "magnifyingglass",
                        description: Text(searchText.isEmpty ? "No installed apps found." : "Try a different search query.")
                    )
                } else {
                    ScrollView(.vertical, showsIndicators: true) {
                        LazyVGrid(columns: libraryColumns, spacing: 8) {
                            ForEach(apps, id: \.bundleID) { app in
                                LibraryAction(
                                    title: app.name, icon: Image(nsImage: app.icon),
                                    slotIndex: selectedSlot,
                                    onSelect: {
                                        if let slot = selectedSlot {
                                            store.assignAppTile(bundleID: app.bundleID, name: app.name, icon: app.icon, toSlot: slot)
                                            selectedSlot = nil
                                        }
                                    }
                                )
                                .onDrag {
                                    let payload = DragTilePayload(
                                        kind: .app,
                                        bundleID: app.bundleID,
                                        appName: app.name,
                                        control: nil,
                                        url: nil,
                                        websiteName: nil,
                                        shortcutName: nil
                                    )
                                    return payload.itemProvider
                                }
                            }
                        }
                        .padding(.horizontal, 22).padding(.vertical, 12)
                    }
                }
            }
        }
        .onAppear {
            cache.loadIfNeeded()
        }
    }
}

// MARK: - Shortcuts Tab

struct ShortcutsLibraryGrid: View {
    @EnvironmentObject var store: PageStore

    @Binding var selectedSlot: Int?
    let searchText: String

    @StateObject private var cache = ShortcutsCache.shared

    var body: some View {
        VStack(spacing: 0) {
            if cache.isLoading {
                VStack(spacing: 8) {
                    ProgressView()
                    Text("Loading macOS Shortcuts…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = cache.loadError {
                ContentUnavailableView("Error", systemImage: "exclamationmark.triangle", description: Text(error))
            } else {
                let shortcuts = cache.filtered(searchText: searchText)
                if shortcuts.isEmpty {
                    ContentUnavailableView(
                        searchText.isEmpty ? "No shortcuts" : "No matches",
                        systemImage: searchText.isEmpty ? "bolt.fill" : "magnifyingglass",
                        description: Text(searchText.isEmpty ? "No Shortcuts created in the Shortcuts app." : "Try a different search.")
                    )
                } else {
                    ScrollView(.vertical, showsIndicators: true) {
                        LazyVGrid(columns: libraryColumns, spacing: 8) {
                            ForEach(shortcuts, id: \.self) { name in
                                LibraryAction(
                                    title: name, icon: Image(systemName: "bolt.fill"), tint: .secondary,
                                    slotIndex: selectedSlot,
                                    onSelect: {
                                        if let slot = selectedSlot {
                                            let tile = DeckTile(slotIndex: slot, tileType: .shortcut(name: name))
                                            store.assignTile(tile, toSlot: slot)
                                            selectedSlot = nil
                                        }
                                    }
                                )
                                .onDrag {
                                    let payload = DragTilePayload(
                                        kind: .shortcut,
                                        bundleID: nil,
                                        appName: nil,
                                        control: nil,
                                        url: nil,
                                        websiteName: nil,
                                        shortcutName: name
                                    )
                                    return payload.itemProvider
                                }
                            }
                        }
                        .padding(.horizontal, 22).padding(.vertical, 12)
                    }
                }
            }
        }
        .onAppear {
            cache.loadIfNeeded()
        }
    }
}

// MARK: - Websites Tab

struct WebsitesLibraryGrid: View {
    @EnvironmentObject var store: PageStore
    @StateObject private var customWebsitesStore = CustomWebsitesStore.shared

    @Binding var selectedSlot: Int?
    var searchText: String = ""

    @State private var customURL: String = ""
    @State private var customName: String = ""
    @State private var isAddingExpanded: Bool = false

    private let defaultPopularSites: [(name: String, url: String)] = [
        ("YouTube", "https://youtube.com"),
        ("ChatGPT", "https://chatgpt.com"),
        ("GitHub", "https://github.com"),
        ("Google", "https://google.com"),
        ("Spotify", "https://spotify.com"),
        ("Netflix", "https://netflix.com"),
        ("Twitter / X", "https://x.com"),
        ("Instagram", "https://instagram.com"),
        ("Notion", "https://notion.so"),
        ("Figma", "https://figma.com"),
        ("Gmail", "https://mail.google.com"),
        ("Reddit", "https://reddit.com"),
        ("Twitch", "https://twitch.tv"),
        ("Discord", "https://discord.com"),
        ("WhatsApp", "https://web.whatsapp.com"),
        ("Apple", "https://apple.com"),
    ]

    private var filteredPopularSites: [(name: String, url: String)] {
        if searchText.isEmpty { return defaultPopularSites }
        return defaultPopularSites.filter {
            $0.name.localizedCaseInsensitiveContains(searchText) ||
            $0.url.localizedCaseInsensitiveContains(searchText)
        }
    }

    private var filteredCustomSites: [CustomWebsiteItem] {
        if searchText.isEmpty { return customWebsitesStore.customSites }
        return customWebsitesStore.customSites.filter {
            $0.name.localizedCaseInsensitiveContains(searchText) ||
            $0.url.localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 14) {
                // Custom Website Add Bar
                HStack(spacing: 8) {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(Color.accentColor)

                    TextField("Website URL (e.g. twitch.tv, cnbc.com)…", text: $customURL)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .onSubmit { addCustomWebsite() }

                    TextField("Name (optional)", text: $customName)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .frame(width: 110)
                        .onSubmit { addCustomWebsite() }

                    Button {
                        addCustomWebsite()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "plus")
                                .font(.system(size: 10, weight: .bold))
                            Text("Add Site")
                                .font(.system(size: 11, weight: .semibold))
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(customURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.white.opacity(0.06))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.white.opacity(0.1), lineWidth: 0.8)
                )
                .padding(.horizontal, 14)
                .padding(.top, 10)

                // 1. Custom Websites Section (if any exist)
                if !filteredCustomSites.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("MY CUSTOM SITES")
                                .font(.system(size: 10, weight: .bold, design: .rounded))
                                .foregroundStyle(.secondary)
                                .tracking(0.6)

                            Text("(\(filteredCustomSites.count))")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.secondary.opacity(0.8))
                        }
                        .padding(.horizontal, 14)

                        LazyVGrid(columns: libraryColumns, spacing: 8) {
                            ForEach(filteredCustomSites) { site in
                                WebsiteKeycapChip(
                                    name: site.name,
                                    url: site.url,
                                    slotIndex: selectedSlot,
                                    isCustom: true,
                                    onDelete: {
                                        withAnimation(.spring(response: 0.15, dampingFraction: 0.8)) {
                                            customWebsitesStore.remove(url: site.url)
                                        }
                                    },
                                    onSelect: {
                                        assignWebsiteToSlot(name: site.name, url: site.url)
                                    }
                                )
                                .onDrag {
                                    createDragProvider(name: site.name, url: site.url)
                                }
                            }
                        }
                        .padding(.horizontal, 14)
                    }
                }

                // 2. Popular Websites Section
                VStack(alignment: .leading, spacing: 8) {
                    Text("POPULAR SITES")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(.secondary)
                        .tracking(0.6)
                        .padding(.horizontal, 14)

                    LazyVGrid(columns: libraryColumns, spacing: 8) {
                        ForEach(filteredPopularSites, id: \.name) { site in
                            WebsiteKeycapChip(
                                name: site.name,
                                url: site.url,
                                slotIndex: selectedSlot,
                                isCustom: false,
                                onDelete: nil,
                                onSelect: {
                                    assignWebsiteToSlot(name: site.name, url: site.url)
                                }
                            )
                            .onDrag {
                                createDragProvider(name: site.name, url: site.url)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.bottom, 14)
                }
            }
        }
    }

    private func addCustomWebsite() {
        let trimmedURL = customURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty else { return }
        let trimmedName = customName.trimmingCharacters(in: .whitespacesAndNewlines)

        withAnimation(.spring(response: 0.15, dampingFraction: 0.8)) {
            customWebsitesStore.add(name: trimmedName, url: trimmedURL)
        }

        // If a slot is currently selected, assign it directly
        if selectedSlot != nil {
            var normalized = trimmedURL
            if !normalized.lowercased().hasPrefix("http://") && !normalized.lowercased().hasPrefix("https://") {
                normalized = "https://\(normalized)"
            }
            let host = URL(string: normalized)?.host ?? normalized
            let siteName = trimmedName.isEmpty ? host : trimmedName
            assignWebsiteToSlot(name: siteName, url: normalized)
        }

        customURL = ""
        customName = ""
    }

    private func assignWebsiteToSlot(name: String, url: String) {
        if let slot = selectedSlot {
            let cached = WebsiteIconLoader.cachedIconData(for: url)
            let tile = DeckTile(
                slotIndex: slot,
                tileType: .website(url: url, name: name),
                iconData: cached
            )
            store.assignTile(tile, toSlot: slot)
            selectedSlot = nil
        }
    }

    private func createDragProvider(name: String, url: String) -> NSItemProvider {
        let payload = DragTilePayload(
            kind: .website,
            bundleID: nil,
            appName: nil,
            control: nil,
            url: url,
            websiteName: name,
            shortcutName: nil
        )
        return payload.itemProvider
    }
}

private struct WebsiteKeycapChip: View {
    let name: String
    let url: String
    let slotIndex: Int?
    var isCustom: Bool = false
    var onDelete: (() -> Void)? = nil
    let onSelect: () -> Void

    @State private var iconData: Data? = nil
    @State private var isHovered = false

    var body: some View {
        LibraryAction(title: name,
                      icon: iconData.flatMap { TileImageCache.image(for: $0) }.map { Image(nsImage: $0) } ?? Image(systemName: "globe"),
                      slotIndex: slotIndex, onSelect: onSelect)
        .overlay(alignment: .trailing) {
            if isCustom && isHovered, let onDelete {
                Button(action: onDelete) {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.white, .red)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Delete \(name)")
                .padding(6)
            }
        }
        .onHover { isHovered = $0 }
        .onAppear {
            if iconData == nil {
                if let cached = WebsiteIconLoader.cachedIconData(for: url) {
                    self.iconData = cached
                }
            }
        }
        .task {
            if iconData == nil {
                if let data = await WebsiteIconLoader.iconData(for: url) {
                    self.iconData = data
                }
            }
        }
        .contextMenu {
            if isCustom, let onDelete {
                Button(role: .destructive) {
                    onDelete()
                } label: {
                    Label("Delete Custom Site", systemImage: "trash")
                }
            }
        }
        .help(slotIndex.map { "Click to assign key \($0 + 1), or drag onto a key" } ?? "Drag onto a key to replace it")
    }
}

// MARK: - Setup & Macro Recorder Tab

struct SetupLibraryGrid: View {
    @EnvironmentObject var store: PageStore

    @Binding var selectedSlot: Int?

    @State private var hasAX = SystemActionEngine.shared.hasAccessibilityPermission

    var body: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(spacing: 16) {
                // Macro Recorder Component
                MacroRecorderView(
                    selectedSlot: $selectedSlot
                )

                // Accessibility & Connection Helpers
                HStack(spacing: 10) {
                    SetupStatusCard(
                        title: hasAX ? "Accessibility Active" : "Grant Accessibility",
                        subtitle: hasAX ? "Media keys & system controls ready" : "Required for keyboard and system control",
                        icon: hasAX ? "checkmark.seal.fill" : "lock.shield.fill",
                        tint: hasAX ? .green : .orange,
                        actionTitle: hasAX ? nil : "Enable",
                        onAction: {
                            if !hasAX {
                                let granted = SystemActionEngine.shared.refreshAccessibilityPermission(prompt: true)
                                if granted { hasAX = true }
                            }
                        }
                    )

                    SetupStatusCard(
                        title: "Bonjour Service",
                        subtitle: "Ready for connections",
                        icon: "antenna.radiowaves.left.and.right",
                        tint: .blue,
                        actionTitle: nil,
                        onAction: nil
                    )
                }
            }
            .padding(14)
        }
        .onAppear {
            hasAX = SystemActionEngine.shared.refreshAccessibilityPermission(prompt: false)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            hasAX = SystemActionEngine.shared.refreshAccessibilityPermission(prompt: false)
        }
    }
}

private struct SetupStatusCard: View {
    let title: String
    let subtitle: String
    let icon: String
    let tint: Color
    let actionTitle: String?
    let onAction: (() -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 20))
                .foregroundStyle(tint)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .semibold))
                Text(subtitle)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            Spacer()

            if let actionTitle, let onAction {
                Button(actionTitle, action: onAction)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        }
        .padding(12)
        .keycapSurface(isControl: true, cornerRadius: 12)
    }
}

// MARK: - Macro Recorder

struct MacroRecorderView: View {
    @EnvironmentObject var store: PageStore

    @Binding var selectedSlot: Int?

    @State private var recordedKeyCode: UInt16? = nil
    @State private var keyString: String = ""
    @State private var isRecording: Bool = false

    @State private var modifiers: NSEvent.ModifierFlags = []

    private func toggle(_ flag: NSEvent.ModifierFlags) -> Binding<Bool> {
        Binding(get: { modifiers.contains(flag) }, set: { enabled in
            if enabled { modifiers.insert(flag) } else { modifiers.remove(flag) }
        })
    }

    private var fullDisplayString: String {
        guard recordedKeyCode != nil else { return "" }
        var str = ""
        if modifiers.contains(.control) { str += "⌃" }
        if modifiers.contains(.option) { str += "⌥" }
        if modifiers.contains(.shift) { str += "⇧" }
        if modifiers.contains(.command) { str += "⌘" }
        str += keyString
        return str
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Custom Key Combo / Macro")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Text("Drag or assign to any slot")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            // Modifier Key Toggles
            HStack(spacing: 6) {
                Toggle("⌘ Cmd", isOn: toggle(.command)).toggleStyle(.button)
                Toggle("⌥ Opt", isOn: toggle(.option)).toggleStyle(.button)
                Toggle("⌃ Ctrl", isOn: toggle(.control)).toggleStyle(.button)
                Toggle("⇧ Shift", isOn: toggle(.shift)).toggleStyle(.button)
            }
            .controlSize(.small)

            // Input Recording Field & Add Button
            HStack(spacing: 8) {
                ZStack(alignment: .trailing) {
                    NativeMacroRecorderField(
                        isRecording: $isRecording,
                        fullDisplayString: fullDisplayString
                    ) { code, label, held in
                        modifiers = recordedKeyCode == nil ? modifiers.union(held) : held
                        recordedKeyCode = code
                        keyString = label
                    }
                    .frame(height: 32)

                    if !keyString.isEmpty && !isRecording {
                        Button {
                            clear()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .padding(.trailing, 8)
                    }
                }

                Button("Assign to Slot") {
                    addMacro()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(recordedKeyCode == nil || isRecording || selectedSlot == nil)
            }
        }
        .padding(12)
        .keycapSurface(isControl: true, cornerRadius: 12)
    }

    private func clear() {
        recordedKeyCode = nil
        keyString = ""
        isRecording = false
        modifiers = []
    }

    private func addMacro() {
        guard let slot = selectedSlot, let code = recordedKeyCode else { return }

        let macroString = "MACRO|\(code)|\(modifiers.rawValue)"
        var tile = DeckTile(slotIndex: slot, tileType: .shortcut(name: macroString))
        tile.customLabel = fullDisplayString
        tile.iconData = createTextIcon(text: fullDisplayString)

        store.assignTile(tile, toSlot: slot)
        selectedSlot = nil
    }

    private func createTextIcon(text: String) -> Data? {
        let size = CGSize(width: 128, height: 128)
        let image = NSImage(size: size)
        image.lockFocus()

        let width = text.size(withAttributes: [.font: NSFont.boldSystemFont(ofSize: 64)]).width
        let fontSize = 64 * min(1, 120 / max(1, width))
        let font = NSFont.systemFont(ofSize: fontSize, weight: .bold)
        let paragraphStyle = NSMutableParagraphStyle()
        paragraphStyle.alignment = .center
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.white,
            .paragraphStyle: paragraphStyle
        ]

        let stringSize = text.size(withAttributes: attributes)
        let point = CGPoint(
            x: (size.width - stringSize.width) / 2,
            y: (size.height - stringSize.height) / 2
        )

        text.draw(at: point, withAttributes: attributes)
        image.unlockFocus()
        return image.pngData(size: size)
    }
}

struct NativeMacroRecorderField: NSViewRepresentable {
    @Binding var isRecording: Bool
    let fullDisplayString: String
    let onRecord: (UInt16, String, NSEvent.ModifierFlags) -> Void

    func makeNSView(context: Context) -> MacroRecorderNSView {
        let view = MacroRecorderNSView()
        view.onStateChange = { isRecording = $0 }
        return view
    }

    func updateNSView(_ nsView: MacroRecorderNSView, context: Context) {
        nsView.onRecord = onRecord
        nsView.displayString = fullDisplayString
        nsView.isRecording = isRecording
        nsView.needsDisplay = true
    }
}

class MacroRecorderNSView: NSView {
    var displayString: String = ""
    var isRecording: Bool = false

    var onRecord: ((UInt16, String, NSEvent.ModifierFlags) -> Void)?
    var onStateChange: ((Bool) -> Void)?

    private var helper: MacroRecorderHelper?

    override var acceptsFirstResponder: Bool { true }
    
    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: 32)
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        guard !isRecording, let window, window.makeFirstResponder(self) else { return }
        isRecording = true
        onStateChange?(true)
        needsDisplay = true

        if helper == nil {
            helper = MacroRecorderHelper()
            helper?.onEvent = { [weak self] cgEvent in
                guard let self = self, self.isRecording else { return }
                if let nsEvent = NSEvent(cgEvent: cgEvent) {
                    self.handleKeyEvent(nsEvent)
                }
            }
        }
        helper?.start()
        NotificationCenter.default.addObserver(self, selector: #selector(endRecording),
                                               name: NSWindow.didResignKeyNotification, object: window)
    }

    @objc private func endRecording() {
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        isRecording = false
        onStateChange?(false)
        needsDisplay = true
        helper?.stop()
    }

    override func resignFirstResponder() -> Bool {
        if isRecording { endRecording() }
        return super.resignFirstResponder()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil && isRecording { endRecording() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if isRecording {
            handleKeyEvent(event)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    private func handleKeyEvent(_ event: NSEvent) {
        let keyCode = event.keyCode
        var str = ""
        let chars = (event.characters(byApplyingModifiers: []) ?? event.charactersIgnoringModifiers ?? "").uppercased()

        if !chars.isEmpty {
            switch keyCode {
            case 36: str = "RETURN"
            case 48: str = "TAB"
            case 49: str = "SPACE"
            case 51: str = "DELETE"
            case 53: str = "ESC"
            case 123: str = "←"
            case 124: str = "→"
            case 125: str = "↓"
            case 126: str = "↑"
            default:
                if let value = chars.unicodeScalars.first?.value, (0xF704...0xF726).contains(value) {
                    str = "F\(value - 0xF704 + 1)"
                } else { str = chars }
            }
        } else {
            str = "Key \(keyCode)"
        }

        onRecord?(keyCode, str, event.modifierFlags.intersection([.command, .option, .control, .shift]))
        endRecording()
        window?.makeFirstResponder(nil)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)

        let bounds = self.bounds
        guard bounds.width > 2, bounds.height > 2 else { return }

        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 6, yRadius: 6)

        if isRecording {
            NSColor.controlAccentColor.setStroke()
            path.lineWidth = 2
        } else {
            NSColor.separatorColor.setStroke()
            path.lineWidth = 1
        }

        NSColor.controlBackgroundColor.setFill()
        path.fill()
        path.stroke()

        let textToDraw: String
        let textColor: NSColor

        if isRecording {
            textToDraw = "Listening for key press…"
            textColor = .secondaryLabelColor
        } else if !displayString.isEmpty {
            textToDraw = displayString
            textColor = .labelColor
        } else {
            textToDraw = "Click to record shortcut key"
            textColor = .secondaryLabelColor
        }

        let font = isRecording || displayString.isEmpty ? NSFont.systemFont(ofSize: 12) : NSFont.monospacedSystemFont(ofSize: 13, weight: .bold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: textColor
        ]

        let stringSize = textToDraw.size(withAttributes: attrs)
        let width = max(0, bounds.width - 20)
        let height = max(0, stringSize.height)
        let rect = NSRect(
            x: 10,
            y: (bounds.height - height) / 2,
            width: width,
            height: height
        )
        textToDraw.draw(in: rect, withAttributes: attrs)
    }
}
