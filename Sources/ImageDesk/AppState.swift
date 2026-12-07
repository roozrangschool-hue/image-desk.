import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers

enum FileKind {
    static let raster: Set<String> = [
        "jpg", "jpeg", "png", "gif", "bmp", "tif", "tiff", "webp", "heic", "heif", "avif", "jp2",
        "psd", "dng", "cr2", "cr3", "nef", "arw"
    ]
    static let pdfLike: Set<String> = ["pdf", "ai"]
    static let vectorViaQuickLook: Set<String> = ["svg", "eps"]
    static let quickLookFirst: Set<String> = ["psd", "svg", "eps"]
    static let illustrator: Set<String> = ["ai", "eps", "svg"]
    static let all: Set<String> = raster.union(pdfLike).union(vectorViaQuickLook)
}

struct ImageItem: Identifiable, Hashable {
    let url: URL
    let name: String
    let modified: Date
    let width: Int
    let height: Int
    var id: URL { url }
    var sizeText: String { width > 0 ? "\(width)×\(height)" : url.pathExtension.uppercased() }
}

struct FolderItem: Identifiable, Hashable {
    let url: URL
    let name: String
    let modified: Date
    var id: URL { url }
}

struct ScanResult: Equatable {
    var items: [ImageItem]
    var folders: [FolderItem]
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
    @Published private(set) var folders: [FolderItem] = []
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
    @Published var expanded: Set<String> = []      // sidebar: expanded folder paths
    @Published var treeVersion = 0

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
    var draggingURLs: [URL] = []
    private var rawItems: [ImageItem] = []
    private var rawFolders: [FolderItem] = []
    private var timer: Timer?
    private var scanning = false
    private var generation = 0
    private var selectAfterScan: URL?
    private var childCache: [String: [FolderNode]] = [:]

    /// Folders first, then images — the order shown in the grid.
    var orderedURLs: [URL] { folders.map(\.url) + items.map(\.url) }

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
        rawFolders = []; folders = []
        isLoading = true
        UserDefaults.standard.set(url.path, forKey: "lastFolder")
        expandAncestors(of: url)
        invalidateTree()
        rescan()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.rescan() }
        }
    }

    func goUp() {
        guard let f = folder else { return }
        let parent = f.deletingLastPathComponent()
        guard parent.standardizedFileURL.path != f.standardizedFileURL.path else { return }
        open(parent)
        selectAfterScan = f
    }

    private func rescan() {
        guard let folder, !scanning else { return }
        scanning = true
        let cache = Dictionary(rawItems.map { ($0.url, $0) }, uniquingKeysWith: { a, _ in a })
        let gen = generation
        Task.detached(priority: .utility) {
            let result = AppState.scan(folder, cache: cache)
            await MainActor.run { [weak self] in self?.apply(result, for: folder, gen: gen) }
        }
    }

    private func apply(_ result: ScanResult, for f: URL, gen: Int) {
        scanning = false
        guard gen == generation, f == folder else { return }
        isLoading = false
        guard result.items != rawItems || result.folders != rawFolders else { return }
        if result.folders != rawFolders { invalidateTree() }
        rawItems = result.items
        rawFolders = result.folders
        applySort()
        let urls = Set(result.items.map(\.url)).union(result.folders.map(\.url))
        for i in slots.indices { if let s = slots[i], !urls.contains(s) { slots[i] = nil } }
        selection = selection.intersection(urls)
        if let a = anchor, !urls.contains(a) { anchor = nil }
        if let s = selectAfterScan {
            if let match = urls.first(where: { $0.standardizedFileURL.path == s.standardizedFileURL.path }) {
                selection = [match]; anchor = match
            }
            selectAfterScan = nil
        }
    }

    nonisolated static func scan(_ folder: URL, cache: [URL: ImageItem]) -> ScanResult {
        let exts = FileKind.all
        let keys: [URLResourceKey] = [.contentModificationDateKey, .isDirectoryKey, .isPackageKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]) else { return ScanResult(items: [], folders: []) }
        var out: [ImageItem] = []
        var dirs: [FolderItem] = []
        for u in urls {
            let v = try? u.resourceValues(forKeys: Set(keys))
            let date = v?.contentModificationDate ?? .distantPast
            if v?.isDirectory == true {
                if v?.isPackage != true {
                    dirs.append(FolderItem(url: u, name: u.lastPathComponent, modified: date))
                }
                continue
            }
            let ext = u.pathExtension.lowercased()
            guard exts.contains(ext) else { continue }
            if let c = cache[u], c.modified == date { out.append(c); continue }
            var w = 0, h = 0
            if FileKind.pdfLike.contains(ext) {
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
        return ScanResult(items: out, folders: dirs)
    }

    private func applySort() {
        let asc = ascending
        let key = sortKey
        let less: (String, Date, String, Date) -> Bool = { an, ad, bn, bd in
            switch key {
            case .name:
                let r = an.localizedStandardCompare(bn)
                return asc ? r == .orderedAscending : r == .orderedDescending
            case .date:
                return asc ? ad < bd : ad > bd
            }
        }
        items = rawItems.sorted { less($0.name, $0.modified, $1.name, $1.modified) }
        folders = rawFolders.sorted { less($0.name, $0.modified, $1.name, $1.modified) }
    }

    // MARK: Selection & navigation

    func index(of url: URL) -> Int? { items.firstIndex { $0.url == url } }

    func click(_ item: ImageItem) { click(url: item.url) }

    func click(url: URL) {
        let flags = NSEvent.modifierFlags
        let order = orderedURLs
        if flags.contains(.shift), let a = anchor,
           let i = order.firstIndex(of: a), let j = order.firstIndex(of: url) {
            selection = Set(order[min(i, j)...max(i, j)])
        } else if flags.contains(.command) {
            if selection.contains(url) { selection.remove(url) } else { selection.insert(url) }
            anchor = url
        } else {
            selection = [url]; anchor = url
        }
    }

    func move(_ d: Int, vertical: Bool = false) {
        if mode == .compare && previewURL == nil {
            if !vertical, !items.isEmpty { stepSlot(d) }
            return
        }
        let order = orderedURLs
        guard !order.isEmpty else { return }
        let cur = anchor.flatMap { order.firstIndex(of: $0) } ?? (d > 0 ? -1 : order.count)
        let n = min(max(cur + d, 0), order.count - 1)
        let u = order[n]
        selection = [u]; anchor = u
        if previewURL != nil, index(of: u) != nil { previewURL = u }
    }

    func togglePreview() {
        if previewURL != nil { previewURL = nil; return }
        if mode == .compare { previewURL = slots[activeSlot]; return }
        if let a = anchor, index(of: a) != nil { previewURL = a }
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

    // MARK: Info & opening

    var infoItem: ImageItem? {
        let u: URL? = mode == .compare ? slots[activeSlot] : (selection.count == 1 ? selection.first : nil)
        guard let u else { return nil }
        return items.first { $0.url == u }
    }

    /// Image files the current action applies to (folders excluded).
    var urlsForPhotoshop: [URL] {
        if mode == .compare { return slots[activeSlot].map { [$0] } ?? [] }
        return items.filter { selection.contains($0.url) }.map(\.url)
    }

    /// Files and folders the current action applies to.
    var currentEntryURLs: [URL] {
        if mode == .compare { return slots[activeSlot].map { [$0] } ?? [] }
        return orderedURLs.filter { selection.contains($0) }
    }

    /// Return / double-click: a folder opens, .ai/.eps/.svg go to Illustrator, the rest to Photoshop.
    func openSelected() {
        if mode == .grid {
            let fs = folders.filter { selection.contains($0.url) }
            if fs.count == 1 && urlsForPhotoshop.isEmpty { open(fs[0].url); return }
        }
        let urls = urlsForPhotoshop
        guard !urls.isEmpty else { return }
        let ai = urls.filter { FileKind.illustrator.contains($0.pathExtension.lowercased()) }
        let rest = urls.filter { !FileKind.illustrator.contains($0.pathExtension.lowercased()) }
        if !ai.isEmpty {
            if appURL(bundleID: "com.adobe.illustrator") != nil {
                open(ai, bundleID: "com.adobe.illustrator", name: "Illustrator")
            } else {
                openWithDefault(ai)
            }
        }
        if !rest.isEmpty { open(rest, bundleID: "com.adobe.Photoshop", name: "Photoshop") }
    }

    // MARK: Create / rename / trash / move

    private func showError(_ message: String) {
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = message
        a.runModal()
    }

    private func isDirectory(_ u: URL) -> Bool {
        (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
    }

    func newFolder(in parent: URL? = nil) {
        guard let target = parent ?? folder else { return }
        let alert = NSAlert()
        alert.messageText = "New Folder"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.stringValue = "untitled folder"
        alert.accessoryView = field
        alert.addButton(withTitle: "Create")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.contains("/"), !name.contains(":") else {
            showError("Invalid name."); return
        }
        let dest = target.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: dest.path) {
            showError("An item named “\(name)” already exists."); return
        }
        do { try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: false) }
        catch { showError(error.localizedDescription); return }
        generation += 1
        invalidateTree()
        expanded.insert(target.standardizedFileURL.path)
        guard target.standardizedFileURL.path == folder?.standardizedFileURL.path else { return }
        rawFolders.append(FolderItem(url: dest, name: name, modified: Date()))
        applySort()
        selection = [dest]; anchor = dest
    }

    func renameSelected() {
        let urls = currentEntryURLs
        guard urls.count == 1, let u = urls.first else { return }
        rename(u)
    }

    func rename(_ url: URL) {
        if isProtected(url) {
            showError("“\(url.lastPathComponent)” is a system folder and can't be renamed."); return
        }
        let isDir = isDirectory(url)
        let ext = isDir ? "" : url.pathExtension
        let alert = NSAlert()
        alert.messageText = "Rename"
        alert.informativeText = ext.isEmpty ? "" : "The .\(ext) extension is kept."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.stringValue = isDir ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        var base = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !ext.isEmpty, base.lowercased().hasSuffix("." + ext.lowercased()) {
            base = String(base.dropLast(ext.count + 1))
        }
        guard !base.isEmpty, !base.contains("/"), !base.contains(":") else {
            showError("Invalid name."); return
        }
        let newName = ext.isEmpty ? base : base + "." + ext
        if newName == url.lastPathComponent { return }
        let dest = url.deletingLastPathComponent().appendingPathComponent(newName)
        let sameFileDifferentCase = dest.path.lowercased() == url.path.lowercased()
        if !sameFileDifferentCase && FileManager.default.fileExists(atPath: dest.path) {
            showError("An item named “\(newName)” already exists."); return
        }
        do { try FileManager.default.moveItem(at: url, to: dest) }
        catch { showError(error.localizedDescription); return }

        generation += 1
        invalidateTree()
        let inCurrent = url.deletingLastPathComponent().standardizedFileURL.path == folder?.standardizedFileURL.path
        if relocateIfNeeded(from: url, to: dest) { return }
        guard inCurrent else { return }
        if isDir {
            if let i = rawFolders.firstIndex(where: { $0.url == url }) {
                rawFolders[i] = FolderItem(url: dest, name: newName, modified: rawFolders[i].modified)
                applySort()
            }
        } else if let i = rawItems.firstIndex(where: { $0.url == url }) {
            let old = rawItems[i]
            let mod = (try? dest.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? old.modified
            rawItems[i] = ImageItem(url: dest, name: newName, modified: mod,
                                    width: old.width, height: old.height)
            applySort()
        }
        selection = [dest]; anchor = dest
        for k in slots.indices where slots[k] == url { slots[k] = dest }
        if previewURL == url { previewURL = dest }
    }

    func trashSelected() { trash(currentEntryURLs) }

    /// Moves files and folders to the Trash (recoverable from Finder).
    func trash(_ input: [URL]) {
        let blocked = input.filter { isProtected($0) }
        if let b = blocked.first {
            showError("“\(b.lastPathComponent)” is a system folder and can't be moved to the Trash.")
        }
        let urls = input.filter { !isProtected($0) }
        guard !urls.isEmpty else { return }
        let hasFolder = urls.contains { isDirectory($0) }
        if urls.count > 1 || hasFolder {
            let a = NSAlert()
            if urls.count == 1 {
                a.messageText = "Move “\(urls[0].lastPathComponent)” and everything in it to the Trash?"
            } else if hasFolder {
                a.messageText = "Move \(urls.count) items, including folders, to the Trash?"
            } else {
                a.messageText = "Move \(urls.count) items to the Trash?"
            }
            a.addButton(withTitle: "Move to Trash")
            a.addButton(withTitle: "Cancel")
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        let order = orderedURLs
        let idxs = urls.compactMap { order.firstIndex(of: $0) }
        let firstIndex = idxs.min() ?? 0
        var removed = Set<URL>()
        for u in urls {
            do { try FileManager.default.trashItem(at: u, resultingItemURL: nil); removed.insert(u) }
            catch { showError(error.localizedDescription) }
        }
        guard !removed.isEmpty else { return }

        generation += 1
        invalidateTree()
        for u in removed where relocateIfNeeded(from: u, to: nil) { return }
        rawItems.removeAll { removed.contains($0.url) }
        rawFolders.removeAll { removed.contains($0.url) }
        applySort()
        for k in slots.indices { if let s = slots[k], removed.contains(s) { slots[k] = nil } }
        if let pv = previewURL, removed.contains(pv) { previewURL = nil }
        guard !idxs.isEmpty else { return }
        selection = []; anchor = nil
        let order2 = orderedURLs
        if mode == .grid, !order2.isEmpty {
            let u = order2[min(firstIndex, order2.count - 1)]
            selection = [u]; anchor = u
        }
    }

    /// Moves files/folders into `dest`. Name clashes are kept apart ("name 2.ext").
    func move(_ urls: [URL], into dest: URL) {
        let fm = FileManager.default
        let destPath = dest.standardizedFileURL.path
        var moved = Set<String>()
        var pairs: [(URL, URL)] = []
        var blockedName: String?
        for u in urls {
            let src = u.standardizedFileURL.path
            if isProtected(u) { blockedName = u.lastPathComponent; continue }
            if src == destPath { continue }
            if (src as NSString).deletingLastPathComponent == destPath { continue }
            if destPath.hasPrefix(src + "/") { continue }   // folder into itself
            let target = Self.uniqueURL(dest.appendingPathComponent(u.lastPathComponent))
            do { try fm.moveItem(at: u, to: target); moved.insert(src); pairs.append((u, target)) }
            catch { showError(error.localizedDescription) }
        }
        if let n = blockedName { showError("“\(n)” is a system folder and can't be moved.") }
        guard !moved.isEmpty else { return }

        generation += 1
        invalidateTree()
        for (from, to) in pairs where isDirectory(to) {
            if relocateIfNeeded(from: from, to: to) { return }
        }
        rawItems.removeAll { moved.contains($0.url.standardizedFileURL.path) }
        rawFolders.removeAll { moved.contains($0.url.standardizedFileURL.path) }
        applySort()
        for k in slots.indices {
            if let s = slots[k], moved.contains(s.standardizedFileURL.path) { slots[k] = nil }
        }
        if let pv = previewURL, moved.contains(pv.standardizedFileURL.path) { previewURL = nil }
        selection = selection.filter { !moved.contains($0.standardizedFileURL.path) }
        if let a = anchor, moved.contains(a.standardizedFileURL.path) { anchor = nil }
    }

    func moveToChosenFolder(_ urls: [URL]) {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.prompt = "Move"
        if p.runModal() == .OK, let u = p.url { move(urls, into: u) }
    }

    nonisolated static func uniqueURL(_ url: URL) -> URL {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return url }
        let dir = url.deletingLastPathComponent()
        let ext = url.pathExtension
        let base = url.deletingPathExtension().lastPathComponent
        var n = 2
        while true {
            let name = ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)"
            let candidate = dir.appendingPathComponent(name)
            if !fm.fileExists(atPath: candidate.path) { return candidate }
            n += 1
        }
    }

    // MARK: Sidebar tree & safety

    /// If the open folder (or one of its parents) was renamed, moved or trashed, follow it.
    @discardableResult
    private func relocateIfNeeded(from old: URL, to new: URL?) -> Bool {
        guard let f = folder else { return false }
        let fs = f.standardizedFileURL.path
        let os = old.standardizedFileURL.path
        guard fs == os || fs.hasPrefix(os + "/") else { return false }
        if let new {
            open(URL(fileURLWithPath: new.standardizedFileURL.path + String(fs.dropFirst(os.count))))
        } else {
            open(old.deletingLastPathComponent())
        }
        return true
    }

    private func expandAncestors(of url: URL) {
        var p = url.standardizedFileURL.path
        while p != "/" && !p.isEmpty {
            expanded.insert(p)
            p = (p as NSString).deletingLastPathComponent
        }
    }

    func children(of url: URL) -> [FolderNode] {
        let key = url.standardizedFileURL.path
        if let c = childCache[key] { return c }
        var urls = Self.subfolders(of: url)
        // Desktop, Documents, Downloads and Pictures already have their own entries at the top.
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        if key == home {
            let shortcuts: Set<String> = ["Desktop", "Documents", "Downloads", "Pictures"]
            urls = urls.filter { !shortcuts.contains($0.lastPathComponent) }
        }
        let c = urls.map { FolderNode(url: $0) }
        childCache[key] = c
        return c
    }

    func invalidateTree() {
        childCache.removeAll()
        treeVersion += 1
    }

    nonisolated static func subfolders(of url: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]) else { return [] }
        return urls.filter {
            let v = try? $0.resourceValues(forKeys: Set(keys))
            return v?.isDirectory == true && v?.isPackage != true
        }.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// Home, the standard user folders and system folders can't be renamed, moved or trashed.
    func isProtected(_ url: URL) -> Bool {
        let p = url.standardizedFileURL.path
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        let fixed: Set<String> = [
            home, home + "/Desktop", home + "/Documents", home + "/Downloads", home + "/Pictures",
            home + "/Movies", home + "/Music", home + "/Public", home + "/Library", home + "/Applications",
            "/", "/Users", "/Applications", "/System", "/Library", "/Volumes", "/usr", "/bin", "/private"
        ]
        if fixed.contains(p) { return true }
        return (p as NSString).deletingLastPathComponent == "/Volumes"
    }

    // MARK: Drag & drop

    /// Provider for dragging an item; remembers the whole selection when the item is part of it.
    func dragProvider(for url: URL) -> NSItemProvider {
        draggingURLs = (mode == .grid && selection.contains(url))
            ? orderedURLs.filter { selection.contains($0) } : [url]
        return NSItemProvider(object: url as NSURL)
    }

    func handleDrop(_ providers: [NSItemProvider], into dest: URL) -> Bool {
        guard let p = providers.first(where: { $0.canLoadObject(ofClass: URL.self) }) else { return false }
        _ = p.loadObject(ofClass: URL.self) { url, _ in
            guard let url else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                let inGroup = self.draggingURLs.contains { $0.standardizedFileURL.path == url.standardizedFileURL.path }
                let group = inGroup ? self.draggingURLs : [url]
                self.draggingURLs = []
                self.move(group, into: dest)
            }
        }
        return true
    }

    // MARK: Apps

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

    /// Entries a context-menu action applies to: the whole selection if the clicked one is part of it.
    func targetURLs(for url: URL) -> [URL] {
        if mode == .grid && selection.contains(url) {
            return orderedURLs.filter { selection.contains($0) }
        }
        return [url]
    }

    func targetURLs(for item: ImageItem) -> [URL] { targetURLs(for: item.url) }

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
