import SwiftUI
import AppKit
import ImageIO

struct ImageItem: Identifiable, Hashable {
    let url: URL
    let name: String
    let modified: Date
    let width: Int
    let height: Int
    var id: URL { url }
}

@MainActor
final class AppState: ObservableObject {
    enum Mode { case grid, compare }
    enum SortKey: String, CaseIterable, Identifiable {
        case name = "Name", date = "Date"
        var id: String { rawValue }
    }

    @Published var folder: URL?
    @Published private(set) var items: [ImageItem] = []
    @Published var isLoading = false
    @Published var selection: Set<URL> = []
    @Published var anchor: URL?
    @Published var mode: Mode = .grid {
        didSet { if mode == .compare { prefillSlots() } }
    }
    @Published var sortKey: SortKey = .name { didSet { applySort() } }
    @Published var ascending = true { didSet { applySort() } }
    @Published var thumbSize: Double = 170
    @Published var previewURL: URL?

    // Compare
    @Published var compareCount = 2
    @Published var slots: [URL?] = [nil, nil, nil, nil]
    @Published var activeSlot = 0
    @Published var zoom: CGFloat = 1
    @Published var offset: CGSize = .zero
    var zoomBase: CGFloat = 1
    var panBase: CGSize = .zero
    var dragging = false
    var hoverPanels = false

    var columns = 1
    private var rawItems: [ImageItem] = []
    private var timer: Timer?
    private var scanning = false

    // MARK: Folder

    func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = false
        p.prompt = "Open"
        if p.runModal() == .OK, let u = p.url { open(u) }
    }

    func restoreLastFolder() {
        guard folder == nil,
              let path = UserDefaults.standard.string(forKey: "lastFolder"),
              FileManager.default.fileExists(atPath: path) else { return }
        open(URL(fileURLWithPath: path))
    }

    func open(_ url: URL) {
        folder = url
        selection = []; anchor = nil; previewURL = nil
        slots = [nil, nil, nil, nil]
        rawItems = []; items = []
        isLoading = true
        UserDefaults.standard.set(url.path, forKey: "lastFolder")
        rescan()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.rescan() }
        }
    }

    private func rescan() {
        guard let folder, !scanning else { return }
        scanning = true
        let cache = Dictionary(rawItems.map { ($0.url, $0) }, uniquingKeysWith: { a, _ in a })
        Task.detached(priority: .utility) {
            let result = AppState.scan(folder, cache: cache)
            await MainActor.run { [weak self] in self?.apply(result, for: folder) }
        }
    }

    private func apply(_ result: [ImageItem], for f: URL) {
        scanning = false
        guard f == folder else { return }
        isLoading = false
        guard result != rawItems else { return }
        rawItems = result
        applySort()
        let urls = Set(result.map(\.url))
        for i in slots.indices { if let s = slots[i], !urls.contains(s) { slots[i] = nil } }
        selection = selection.intersection(urls)
        if let a = anchor, !urls.contains(a) { anchor = nil }
    }

    nonisolated static func scan(_ folder: URL, cache: [URL: ImageItem]) -> [ImageItem] {
        let exts: Set<String> = ["jpg", "jpeg", "png", "psd", "pdf", "ai"]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]) else { return [] }
        var out: [ImageItem] = []
        for u in urls where exts.contains(u.pathExtension.lowercased()) {
            let date = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            if let c = cache[u], c.modified == date { out.append(c); continue }
            var w = 0, h = 0
            let ext = u.pathExtension.lowercased()
            if ext == "pdf" || ext == "ai" {
                if let doc = CGPDFDocument(u as CFURL), let page = doc.page(at: 1) {
                    let b = page.getBoxRect(.cropBox)
                    let r = page.rotationAngle
                    let rotated = (r == 90 || r == 270)
                    w = Int((rotated ? b.height : b.width).rounded())
                    h = Int((rotated ? b.width : b.height).rounded())
                }
            } else if let src = CGImageSourceCreateWithURL(u as CFURL, nil),
               let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] {
                w = (p[kCGImagePropertyPixelWidth] as? Int) ?? 0
                h = (p[kCGImagePropertyPixelHeight] as? Int) ?? 0
                if let o = p[kCGImagePropertyOrientation] as? Int, (5...8).contains(o) { swap(&w, &h) }
            }
            out.append(ImageItem(url: u, name: u.lastPathComponent, modified: date, width: w, height: h))
        }
        return out
    }

    private func applySort() {
        let asc = ascending
        let key = sortKey
        items = rawItems.sorted { a, b in
            switch key {
            case .name:
                let r = a.name.localizedStandardCompare(b.name)
                return asc ? r == .orderedAscending : r == .orderedDescending
            case .date:
                return asc ? a.modified < b.modified : a.modified > b.modified
            }
        }
    }

    // MARK: Selection & navigation

    func index(of url: URL) -> Int? { items.firstIndex { $0.url == url } }

    func click(_ item: ImageItem) {
        let flags = NSEvent.modifierFlags
        if flags.contains(.shift), let a = anchor, let i = index(of: a), let j = index(of: item.url) {
            selection = Set(items[min(i, j)...max(i, j)].map(\.url))
        } else if flags.contains(.command) {
            if selection.contains(item.url) { selection.remove(item.url) } else { selection.insert(item.url) }
            anchor = item.url
        } else {
            selection = [item.url]; anchor = item.url
        }
    }

    func move(_ d: Int, vertical: Bool = false) {
        guard !items.isEmpty else { return }
        if mode == .compare && previewURL == nil {
            if !vertical { stepSlot(d) }
            return
        }
        let cur = anchor.flatMap { index(of: $0) } ?? (d > 0 ? -1 : items.count)
        let n = min(max(cur + d, 0), items.count - 1)
        let u = items[n].url
        selection = [u]; anchor = u
        if previewURL != nil { previewURL = u }
    }

    func togglePreview() {
        if previewURL != nil { previewURL = nil; return }
        previewURL = mode == .compare ? slots[activeSlot] : anchor
    }

    // MARK: Compare

    private func prefillSlots() {
        let sel = items.filter { selection.contains($0.url) }.map(\.url)
        if sel.count >= 2 {
            for i in 0..<4 { slots[i] = i < sel.count ? sel[i] : nil }
        } else if slots.allSatisfy({ $0 == nil }) {
            let start = anchor.flatMap { index(of: $0) } ?? 0
            for i in 0..<4 { slots[i] = start + i < items.count ? items[start + i].url : nil }
        }
        activeSlot = 0
        resetView()
    }

    func assignToActive(_ url: URL) {
        slots[activeSlot] = url
        activeSlot = (activeSlot + 1) % compareCount
    }

    private func stepSlot(_ d: Int) {
        if let u = slots[activeSlot], let i = index(of: u) {
            slots[activeSlot] = items[min(max(i + d, 0), items.count - 1)].url
        } else {
            slots[activeSlot] = items.first?.url
        }
    }

    func setZoom(_ z: CGFloat, updateBase: Bool = true) {
        zoom = min(max(z, 1), 16)
        if updateBase { zoomBase = zoom }
        if zoom <= 1.001 { offset = .zero }
    }

    func resetView() {
        zoom = 1; zoomBase = 1; offset = .zero; panBase = .zero
    }

    func handleScroll(_ e: NSEvent) {
        guard mode == .compare, hoverPanels, previewURL == nil else { return }
        if e.modifierFlags.contains(.option) || e.modifierFlags.contains(.command) {
            setZoom(zoom * CGFloat(exp(e.scrollingDeltaY * 0.01)))
        } else if zoom > 1.001 {
            offset = CGSize(width: offset.width + e.scrollingDeltaX,
                            height: offset.height + e.scrollingDeltaY)
        }
    }

    // MARK: Info & Photoshop

    var infoItem: ImageItem? {
        let u: URL? = mode == .compare ? slots[activeSlot] : (selection.count == 1 ? selection.first : nil)
        guard let u else { return nil }
        return items.first { $0.url == u }
    }

    var urlsForPhotoshop: [URL] {
        if mode == .compare { return slots[activeSlot].map { [$0] } ?? [] }
        return items.filter { selection.contains($0.url) }.map(\.url)
    }

    /// Return / double-click: .ai opens in Illustrator, everything else in Photoshop.
    func openSelected() {
        let urls = urlsForPhotoshop
        guard !urls.isEmpty else { return }
        let ai = urls.filter { $0.pathExtension.lowercased() == "ai" }
        let rest = urls.filter { $0.pathExtension.lowercased() != "ai" }
        if !ai.isEmpty {
            if appURL(bundleID: "com.adobe.illustrator") != nil {
                open(ai, bundleID: "com.adobe.illustrator", name: "Illustrator")
            } else {
                openWithDefault(ai)
            }
        }
        if !rest.isEmpty { open(rest, bundleID: "com.adobe.Photoshop", name: "Photoshop") }
    }

    func appURL(bundleID: String) -> URL? {
        if bundleID == "com.adobe.Photoshop" { return Self.photoshopURL() }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID)
    }

    func open(_ urls: [URL], bundleID: String, name: String) {
        guard let app = appURL(bundleID: bundleID) else {
            let a = NSAlert()
            a.messageText = "\(name) not found"
            a.informativeText = "Install \(name) in /Applications to use this feature."
            a.runModal()
            return
        }
        open(urls, appURL: app)
    }

    func open(_ urls: [URL], appURL: URL) {
        NSWorkspace.shared.open(urls, withApplicationAt: appURL, configuration: NSWorkspace.OpenConfiguration())
    }

    func openWithDefault(_ urls: [URL]) {
        for u in urls { NSWorkspace.shared.open(u) }
    }

    func appsToOpen(_ url: URL) -> [URL] {
        NSWorkspace.shared.urlsForApplications(toOpen: url)
    }

    func appName(_ app: URL) -> String {
        FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
    }

    /// Files a context-menu action applies to: the whole selection if the clicked item is part of it.
    func targetURLs(for item: ImageItem) -> [URL] {
        if mode == .grid && selection.contains(item.url) {
            return items.filter { selection.contains($0.url) }.map(\.url)
        }
        return [item.url]
    }

    private static func photoshopURL() -> URL? {
        if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.adobe.Photoshop") { return u }
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: URL(fileURLWithPath: "/Applications"),
                                                     includingPropertiesForKeys: nil) else { return nil }
        for d in dirs.sorted(by: { $0.lastPathComponent > $1.lastPathComponent })
        where d.lastPathComponent.hasPrefix("Adobe Photoshop") {
            let app = d.appendingPathComponent(d.lastPathComponent + ".app")
            if fm.fileExists(atPath: app.path) { return app }
        }
        return nil
    }
}
