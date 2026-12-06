import SwiftUI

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
            Text("\(item.width)×\(item.height)").font(.caption2).foregroundStyle(.tertiary)
        }
        .padding(6)
        .background(selected ? Color.accentColor.opacity(0.22) : .clear)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onDrag { NSItemProvider(contentsOf: item.url) ?? NSItemProvider() }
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
        Button("Rename…") { state.rename(item.url) }
        Button("Move to Trash") { state.trash(urls) }
        Divider()
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(urls) }
        Button("Quick Preview") { state.previewURL = item.url }
    }
}
