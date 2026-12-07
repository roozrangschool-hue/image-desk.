import SwiftUI
import UniformTypeIdentifiers

struct GridView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        GeometryReader { geo in
            let cell = CGFloat(state.thumbSize)
            let spacing: CGFloat = 12
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: cell, maximum: cell + 60), spacing: spacing)],
                              spacing: spacing) {
                        ForEach(state.folders) { f in
                            FolderCell(folder: f, size: cell, selected: state.selection.contains(f.url))
                                .id(f.url)
                                .onTapGesture(count: 2) { state.open(f.url) }
                                .onTapGesture { state.click(url: f.url) }
                                .contextMenu { FolderContextMenu(folder: f) }
                        }
                        ForEach(state.items) { item in
                            ThumbCell(item: item, size: cell, selected: state.selection.contains(item.url))
                                .id(item.url)
                                .onTapGesture(count: 2) {
                                    state.selection = [item.url]; state.anchor = item.url
                                    state.openSelected()
                                }
                                .onTapGesture { state.click(item) }
                                .contextMenu { ItemContextMenu(item: item) }
                        }
                    }
                    .padding(16)
                }
                .contextMenu {
                    Button("New Folder…") { state.newFolder() }
                    if let f = state.folder {
                        Button("Open in Finder") { NSWorkspace.shared.open(f) }
                    }
                }
                .onChange(of: state.anchor) { _, a in
                    if let a { proxy.scrollTo(a) }
                }
            }
            .onAppear { updateColumns(geo.size.width, cell, spacing) }
            .onChange(of: geo.size.width) { _, w in updateColumns(w, cell, spacing) }
            .onChange(of: state.thumbSize) { _, _ in updateColumns(geo.size.width, CGFloat(state.thumbSize), spacing) }
        }
    }

    private func updateColumns(_ width: CGFloat, _ cell: CGFloat, _ spacing: CGFloat) {
        state.columns = max(1, Int((width - 32 + spacing) / (cell + spacing)))
    }
}

struct ThumbCell: View {
    let item: ImageItem
    let size: CGFloat
    let selected: Bool
    @State private var image: NSImage?
    @EnvironmentObject var state: AppState

    private var bucket: Int { max(1, Int((size / 100).rounded(.up))) * 100 }

    var body: some View {
        VStack(spacing: 4) {
            Color(white: 0.16)
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let image {
                        Image(nsImage: image).resizable().scaledToFit().padding(2)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                .overlay(RoundedRectangle(cornerRadius: 3)
                    .stroke(selected ? Color.accentColor : .clear, lineWidth: 2))
            Text(item.name).font(.caption).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(selected ? Color.white : Color.secondary)
            Text(item.sizeText).font(.caption2).foregroundStyle(.tertiary)
        }
        .padding(6)
        .background(selected ? Color.accentColor.opacity(0.22) : .clear)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onDrag { state.dragProvider(for: item.url) }
        .task(id: "\(item.modified.timeIntervalSince1970)|\(bucket)") {
            image = await ThumbnailCache.shared.thumbnail(for: item, bucket: bucket)
        }
    }
}

struct ItemContextMenu: View {
    let item: ImageItem
    @EnvironmentObject var state: AppState

    var body: some View {
        let urls = state.targetURLs(for: item)
        Button("Open in Photoshop") { state.open(urls, bundleID: "com.adobe.Photoshop", name: "Photoshop") }
            .disabled(state.appURL(bundleID: "com.adobe.Photoshop") == nil)
        Button("Open in Illustrator") { state.open(urls, bundleID: "com.adobe.illustrator", name: "Illustrator") }
            .disabled(state.appURL(bundleID: "com.adobe.illustrator") == nil)
        Button("Open with Default App") { state.openWithDefault(urls) }
        Menu("Open With") {
            ForEach(state.appsToOpen(item.url), id: \.self) { app in
                Button(state.appName(app)) { state.open(urls, appURL: app) }
            }
        }
        Divider()
        Menu("Move to") {
            ForEach(state.folders) { f in
                Button(f.name) { state.move(urls, into: f.url) }
            }
            if !state.folders.isEmpty { Divider() }
            Button("Other Folder…") { state.moveToChosenFolder(urls) }
        }
        Button("Rename…") { state.rename(item.url) }
        Button("Move to Trash") { state.trash(urls) }
        Divider()
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(urls) }
        Button("Quick Preview") { state.previewURL = item.url }
    }
}

struct FolderCell: View {
    let folder: FolderItem
    let size: CGFloat
    let selected: Bool
    @EnvironmentObject var state: AppState
    @State private var targeted = false

    var body: some View {
        VStack(spacing: 4) {
            Color(white: 0.16)
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    Image(systemName: "folder.fill")
                        .resizable().scaledToFit()
                        .foregroundStyle(Color(white: 0.55))
                        .padding(size * 0.22)
                }
                .overlay(RoundedRectangle(cornerRadius: 3)
                    .stroke((targeted || selected) ? Color.accentColor : Color.clear, lineWidth: 2))
            Text(folder.name).font(.caption).lineLimit(1).truncationMode(.middle)
                .foregroundStyle(selected ? Color.white : Color.secondary)
            Text("Folder").font(.caption2).foregroundStyle(.tertiary)
        }
        .padding(6)
        .background(targeted ? Color.accentColor.opacity(0.3)
                             : (selected ? Color.accentColor.opacity(0.22) : Color.clear))
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onDrag { state.dragProvider(for: folder.url) }
        .onDrop(of: [.fileURL], isTargeted: $targeted) { providers in
            state.handleDrop(providers, into: folder.url)
        }
    }
}

struct FolderContextMenu: View {
    let folder: FolderItem
    @EnvironmentObject var state: AppState

    var body: some View {
        let urls = state.targetURLs(for: folder.url)
        Button("Open") { state.open(folder.url) }
        Button("Rename…") { state.rename(folder.url) }
        Button("Move to Trash") { state.trash(urls) }
        Divider()
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([folder.url]) }
    }
}
