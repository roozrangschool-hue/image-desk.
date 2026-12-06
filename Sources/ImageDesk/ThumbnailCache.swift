import AppKit
import ImageIO
import QuickLookThumbnailing

final class ThumbnailCache: @unchecked Sendable {
    static let shared = ThumbnailCache()
    private let thumbs = NSCache<NSString, NSImage>()
    private let fulls = NSCache<NSString, NSImage>()

    init() {
        thumbs.totalCostLimit = 400 * 1024 * 1024
        fulls.countLimit = 8
    }

    private static func modDate(_ url: URL) -> Double {
        ((try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate ?? .distantPast).timeIntervalSince1970
    }

    /// Grid / filmstrip thumbnail. PSD goes through Quick Look, others through ImageIO.
    func thumbnail(for item: ImageItem, bucket: Int) async -> NSImage? {
        let key = "\(item.url.path)|\(item.modified.timeIntervalSince1970)|\(bucket)" as NSString
        if let c = thumbs.object(forKey: key) { return c }
        let url = item.url
        let cg: CGImage? = await Task.detached(priority: .utility) { () async -> CGImage? in
            let ext = url.pathExtension.lowercased()
            if FileKind.pdfLike.contains(ext) {
                if let q = await Self.quickLook(url, side: bucket) { return q }
                return Self.renderPDF(url, maxPixel: bucket * 2)
            }
            if FileKind.quickLookFirst.contains(ext) {
                if let q = await Self.quickLook(url, side: bucket) { return q }
                return Self.imageIO(url, maxPixel: bucket * 2)
            }
            if let c = Self.imageIO(url, maxPixel: bucket * 2) { return c }
            return await Self.quickLook(url, side: bucket)
        }.value
        guard let cg else { return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        thumbs.setObject(img, forKey: key, cost: cg.width * cg.height * 4)
        return img
    }

    /// Full-resolution image for compare / preview.
    func full(_ url: URL) async -> NSImage? {
        let key = "\(url.path)|\(Self.modDate(url))" as NSString
        if let c = fulls.object(forKey: key) { return c }
        let cg: CGImage? = await Task.detached(priority: .userInitiated) { () async -> CGImage? in
            let ext = url.pathExtension.lowercased()
            if FileKind.pdfLike.contains(ext) {
                if let c = Self.renderPDF(url, maxPixel: 4000) { return c }
                return await Self.quickLook(url, side: 4000)
            }
            if let src = CGImageSourceCreateWithURL(url as CFURL, nil),
               let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
               let w = p[kCGImagePropertyPixelWidth] as? Int,
               let h = p[kCGImagePropertyPixelHeight] as? Int,
               let c = Self.imageIO(url, maxPixel: max(w, h)) { return c }
            return await Self.quickLook(url, side: 4000)
        }.value
        guard let cg else { return nil }
        let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        fulls.setObject(img, forKey: key)
        return img
    }

    /// Renders page 1 of a PDF (or PDF-compatible .ai) on a white background.
    private static func renderPDF(_ url: URL, maxPixel: Int) -> CGImage? {
        guard let doc = CGPDFDocument(url as CFURL), let page = doc.page(at: 1) else { return nil }
        let box = page.getBoxRect(.cropBox)
        let rot = page.rotationAngle
        let rotated = (rot == 90 || rot == 270)
        let pw = rotated ? box.height : box.width
        let ph = rotated ? box.width : box.height
        guard pw > 0, ph > 0 else { return nil }
        let scale = CGFloat(min(maxPixel, 5000)) / max(pw, ph)
        let w = max(1, Int(pw * scale))
        let h = max(1, Int(ph * scale))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: w, height: h)
        ctx.setFillColor(CGColor(gray: 1, alpha: 1))
        ctx.fill(rect)
        ctx.concatenate(page.getDrawingTransform(.cropBox, rect: rect, rotate: 0, preserveAspectRatio: true))
        ctx.drawPDFPage(page)
        return ctx.makeImage()
    }

    private static func imageIO(_ url: URL, maxPixel: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let o: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, o as CFDictionary)
    }

    private static func quickLook(_ url: URL, side: Int) async -> CGImage? {
        let req = QLThumbnailGenerator.Request(
            fileAt: url, size: CGSize(width: side, height: side), scale: 2,
            representationTypes: .thumbnail)
        return try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req).cgImage
    }
}
