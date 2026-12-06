import SwiftUI

struct CompareView: View {
    @EnvironmentObject var state: AppState
    @State private var monitor: Any?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Picker("", selection: $state.compareCount) {
                    Text("2 up").tag(2)
                    Text("4 up").tag(4)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 120)

                Slider(value: Binding(get: { Double(state.zoom) },
                                      set: { state.setZoom(CGFloat($0)) }), in: 1...16)
                    .frame(width: 180)
                Text(String(format: "×%.1f", state.zoom)).monospacedDigit().frame(width: 44, alignment: .leading)
                Button("Fit") { state.resetView() }
                Spacer()
                Text("Pinch or ⌥-scroll: zoom · scroll/drag: pan · ←/→: change image · double-click: reset")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(8)
            Divider()

            panels
                .background(Color.black)
                .onHover { state.hoverPanels = $0 }

            Divider()
            FilmStrip()
        }
        .onAppear {
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { e in
                MainActor.assumeIsolated { state.handleScroll(e) }
                return e
            }
        }
        .onDisappear {
            if let m = monitor { NSEvent.removeMonitor(m) }
            monitor = nil
            state.hoverPanels = false
        }
    }

    @ViewBuilder private var panels: some View {
        if state.compareCount == 2 {
            HStack(spacing: 2) {
                ComparePanel(index: 0)
                ComparePanel(index: 1)
            }
        } else {
            VStack(spacing: 2) {
                HStack(spacing: 2) { ComparePanel(index: 0); ComparePanel(index: 1) }
                HStack(spacing: 2) { ComparePanel(index: 2); ComparePanel(index: 3) }
            }
        }
    }
}

struct ComparePanel: View {
    let index: Int
    @EnvironmentObject var state: AppState
    @State private var image: NSImage?

    private var url: URL? { state.slots[index] }
    private var item: ImageItem? { url.flatMap { u in state.items.first { $0.url == u } } }
    private var active: Bool { state.activeSlot == index }

    var body: some View {
        ZStack {
            Color(white: 0.08)
            if let image {
                Image(nsImage: image)
                    .resizable().scaledToFit()
                    .scaleEffect(state.zoom)
                    .offset(state.offset)
            } else if url == nil {
                Text("Pick an image from the strip below").foregroundStyle(.tertiary)
            } else {
                ProgressView()
            }
        }
        .clipped()
        .overlay(alignment: .topLeading) {
            if let item {
                Text("\(index + 1) · \(item.name) · \(item.width)×\(item.height)")
                    .font(.caption)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(.black.opacity(0.6), in: Capsule())
                    .padding(8)
            }
        }
        .overlay(Rectangle().stroke(active ? Color.accentColor : .clear, lineWidth: 2))
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { state.resetView() }
        .onTapGesture { state.activeSlot = index }
        .contextMenu { if let item { ItemContextMenu(item: item) } }
        .gesture(
            DragGesture(minimumDistance: 3)
                .onChanged { v in
                    guard state.zoom > 1.001 else { return }
                    if !state.dragging { state.dragging = true; state.panBase = state.offset }
                    state.offset = CGSize(width: state.panBase.width + v.translation.width,
                                          height: state.panBase.height + v.translation.height)
                }
                .onEnded { _ in state.dragging = false }
        )
        .gesture(
            MagnifyGesture()
                .onChanged { state.setZoom(state.zoomBase * $0.magnification, updateBase: false) }
                .onEnded { _ in state.zoomBase = state.zoom }
        )
        .task(id: "\(url?.path ?? "")|\(item?.modified.timeIntervalSince1970 ?? 0)") {
            image = nil
            guard let url else { return }
            image = await ThumbnailCache.shared.full(url)
        }
    }
}

struct FilmStrip: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 6) {
                ForEach(state.items) { item in
                    FilmCell(item: item, used: state.slots.prefix(state.compareCount).contains(item.url))
                        .onTapGesture { state.assignToActive(item.url) }
                }
            }
            .padding(8)
        }
        .frame(height: 96)
        .background(Color(white: 0.13))
    }
}

struct FilmCell: View {
    let item: ImageItem
    let used: Bool
    @State private var image: NSImage?

    var body: some View {
        Color(white: 0.18)
            .frame(width: 80, height: 80)
            .overlay {
                if let image { Image(nsImage: image).resizable().scaledToFit().padding(2) }
            }
            .overlay(Rectangle().stroke(used ? Color.accentColor : .clear, lineWidth: 2))
            .help(item.name)
            .task(id: item.modified) {
                image = await ThumbnailCache.shared.thumbnail(for: item, bucket: 100)
            }
    }
}
