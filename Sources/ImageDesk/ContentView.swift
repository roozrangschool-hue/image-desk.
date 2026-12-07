import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject var state: AppState
    @FocusState private var focused: Bool

    var body: some View {
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 190, ideal: 230, max: 340)
        } detail: {
            VStack(spacing: 0) {
                ZStack {
                    if state.folder == nil {
                        VStack(spacing: 8) {
                            Image(systemName: "photo.on.rectangle.angled").font(.system(size: 44))
                            Text("Open a folder with ⌘O").foregroundStyle(.secondary)
                        }
                        .foregroundStyle(.tertiary)
                    } else if state.mode == .grid {
                        GridView()
                    } else {
                        CompareView()
                    }
                    if let url = state.previewURL { PreviewOverlay(url: url) }
                    if state.isLoading { ProgressView().controlSize(.large) }
                }
                Divider()
                StatusBar()
            }
            .background(Color(white: 0.10))
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .onKeyPress(phases: .down) { handleKey($0) }
        }
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button { state.chooseFolder() } label: { Label("Open", systemImage: "folder") }
                Button { state.goUp() } label: { Label("Up", systemImage: "chevron.up") }
                    .help("Enclosing folder (⌘↑)")
                    .disabled(state.folder == nil)
                Button { state.newFolder() } label: { Label("New Folder", systemImage: "folder.badge.plus") }
                    .help("New folder (⇧⌘N)")
                    .disabled(state.folder == nil)
            }
            ToolbarItem(placement: .principal) {
                Picker("Mode", selection: $state.mode) {
                    Label("Grid", systemImage: "square.grid.2x2").tag(AppState.Mode.grid)
                    Label("Compare", systemImage: "rectangle.split.2x1").tag(AppState.Mode.compare)
                }
                .pickerStyle(.segmented)
            }
            ToolbarItemGroup {
                Menu {
                    Picker("Sort", selection: $state.sortKey) {
                        ForEach(AppState.SortKey.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Toggle("Ascending", isOn: $state.ascending)
                } label: { Label("Sort", systemImage: "arrow.up.arrow.down") }

                if state.mode == .grid {
                    Slider(value: $state.thumbSize, in: 90...320).frame(width: 110)
                }
                Button { state.openSelected() } label: {
                    Label("Open in App", systemImage: "arrow.up.forward.app")
                }
                .help("Open (Return): folders open, AI in Illustrator, others in Photoshop")
                .disabled(state.urlsForPhotoshop.isEmpty)
            }
        }
        .onAppear { focused = true; state.restoreLastFolder() }
        .onChange(of: state.selection) { _, _ in focused = true }
        .onChange(of: state.mode) { _, _ in focused = true }
        .onChange(of: state.folder) { _, _ in focused = true }
    }

    private func handleKey(_ p: KeyPress) -> KeyPress.Result {
        guard state.folder != nil, !p.modifiers.contains(.command) else { return .ignored }
        switch p.key {
        case .space: state.togglePreview(); return .handled
        case .escape:
            if state.previewURL != nil { state.previewURL = nil; return .handled }
            return .ignored
        case .return: state.openSelected(); return .handled
        case .leftArrow: state.move(-1); return .handled
        case .rightArrow: state.move(1); return .handled
        case .upArrow: state.move(-state.columns, vertical: true); return .handled
        case .downArrow: state.move(state.columns, vertical: true); return .handled
        default: return .ignored
        }
    }
}

// MARK: Sidebar

struct FolderNode: Identifiable, Hashable {
    let url: URL
    var id: URL { url }
    var name: String {
        url == FileManager.default.homeDirectoryForCurrentUser ? "Home" : url.lastPathComponent
    }
}

struct SidebarView: View {
    private let roots: [FolderNode] = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let names = ["Desktop", "Documents", "Downloads", "Pictures"]
        var r = names.map { FolderNode(url: home.appendingPathComponent($0)) }
        r.append(FolderNode(url: home))
        if let vols = try? FileManager.default.contentsOfDirectory(
            at: URL(fileURLWithPath: "/Volumes"), includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]) {
            r += vols.map { FolderNode(url: $0) }
        }
        return r.filter { FileManager.default.fileExists(atPath: $0.url.path) }
    }()

    var body: some View {
        List {
            ForEach(roots) { node in FolderRow(node: node) }
        }
        .listStyle(.sidebar)
    }
}

struct FolderRow: View {
    let node: FolderNode
    @EnvironmentObject var state: AppState

    var body: some View {
        let kids = state.children(of: node.url)
        if kids.isEmpty {
            label
        } else {
            DisclosureGroup(isExpanded: expandedBinding) {
                ForEach(kids) { child in FolderRow(node: child) }
            } label: {
                label
            }
        }
    }

    private var key: String { node.url.standardizedFileURL.path }

    private var expandedBinding: Binding<Bool> {
        Binding(
            get: { state.expanded.contains(key) },
            set: { open in
                if open { state.expanded.insert(key) } else { state.expanded.remove(key) }
            })
    }

    private var isCurrent: Bool { state.folder?.standardizedFileURL.path == key }

    private var label: some View {
        Label(node.name, systemImage: "folder")
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 2)
            .background(isCurrent ? Color.accentColor.opacity(0.3) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .contentShape(Rectangle())
            .onTapGesture { state.open(node.url) }
            .onDrag { state.dragProvider(for: node.url) }
            .onDrop(of: [.fileURL], isTargeted: nil) { providers in
                state.handleDrop(providers, into: node.url)
            }
            .contextMenu {
                Button("New Folder Here…") { state.newFolder(in: node.url) }
                Button("Rename…") { state.rename(node.url) }
                    .disabled(state.isProtected(node.url))
                Button("Move to Trash") { state.trash([node.url]) }
                    .disabled(state.isProtected(node.url))
                Divider()
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([node.url]) }
            }
    }
}

// MARK: Status bar

struct StatusBar: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        HStack(spacing: 14) {
            Text("\(state.items.count) images" + (state.folders.isEmpty ? "" : " · \(state.folders.count) folders")).foregroundStyle(.secondary)
            if state.selection.count > 1 { Text("\(state.selection.count) selected").foregroundStyle(.secondary) }
            Spacer()
            if let i = state.infoItem {
                Text(i.name).lineLimit(1).truncationMode(.middle)
                Text(i.width > 0 ? "\(i.width) × \(i.height) px" : i.url.pathExtension.uppercased())
                Text(fileSize(i.url))
                Text(i.modified.formatted(date: .abbreviated, time: .shortened))
            }
        }
        .font(.caption)
        .padding(.horizontal, 12)
        .frame(height: 26)
        .background(Color(white: 0.13))
    }

    private func fileSize(_ url: URL) -> String {
        let n = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
        return ByteCountFormatter.string(fromByteCount: Int64(n), countStyle: .file)
    }
}

// MARK: Preview overlay

struct PreviewOverlay: View {
    let url: URL
    @EnvironmentObject var state: AppState
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            Color.black.opacity(0.97)
            if let image {
                Image(nsImage: image).resizable().scaledToFit().padding(24)
            } else {
                ProgressView()
            }
        }
        .overlay(alignment: .bottom) {
            Text(url.lastPathComponent).font(.callout).foregroundStyle(.secondary).padding(8)
        }
        .contentShape(Rectangle())
        .onTapGesture { state.previewURL = nil }
        .task(id: url) { image = await ThumbnailCache.shared.full(url) }
    }
}
