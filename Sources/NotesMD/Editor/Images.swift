import AppKit
import ImageIO
import UniformTypeIdentifiers

/// An image dropped on or pasted into a note.
enum ImageSource {
    case file(URL)
    case data(Data, type: UTType)
}

/// Puts dropped and pasted images where a note can link to them.
enum ImageImporter {
    static let folderName = "assets"

    /// Where the image ends up: a file already inside the open folder stays where it is; anything
    /// else is copied into an "assets" folder next to the note.
    static func store(_ source: ImageSource, forNote note: URL, root: URL?, now: Date = Date()) throws -> URL {
        switch source {
        case .file(let url):
            let file = url.canonical
            if let root, file.path.hasPrefix(root.path + "/") { return file }
            let destination = try uniqueURL(in: assetsFolder(for: note), name: file.lastPathComponent)
            try FileManager.default.copyItem(at: file, to: destination)
            return destination
        case .data(let data, let type):
            // TIFF (what screenshots and some apps put on the pasteboard) is large; store PNG.
            var bytes = data
            var fileExtension = type.preferredFilenameExtension ?? "png"
            if type.conforms(to: .tiff) || fileExtension == "tiff" {
                guard let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) else {
                    throw AppError("the image couldn’t be read")
                }
                bytes = png
                fileExtension = "png"
            }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            let name = "image-\(formatter.string(from: now)).\(fileExtension)"
            let destination = try uniqueURL(in: assetsFolder(for: note), name: name)
            try bytes.write(to: destination, options: .withoutOverwriting)
            return destination
        }
    }

    /// `![name](path)`, with the path relative to the note.
    static func markdown(for image: URL, fromNote note: URL) -> String {
        let path = relativePath(from: note.deletingLastPathComponent(), to: image)
        let encoded = path
            .replacingOccurrences(of: "%", with: "%25")
            .replacingOccurrences(of: " ", with: "%20")
            .replacingOccurrences(of: "(", with: "%28")
            .replacingOccurrences(of: ")", with: "%29")
        let alt = image.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: "[", with: "")
            .replacingOccurrences(of: "]", with: "")
        return "![\(alt)](\(encoded))"
    }

    static func relativePath(from directory: URL, to file: URL) -> String {
        let base = directory.canonical.pathComponents
        let target = file.canonical.pathComponents
        var common = 0
        while common < base.count, common < target.count - 1, base[common] == target[common] { common += 1 }
        let ups = Array(repeating: "..", count: base.count - common)
        return (ups + target[common...]).joined(separator: "/")
    }

    private static func assetsFolder(for note: URL) throws -> URL {
        let folder = note.deletingLastPathComponent().appendingPathComponent(folderName)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// `name` in `folder`, with spaces turned into dashes and a number added if it's taken.
    static func uniqueURL(in folder: URL, name: String) throws -> URL {
        let clean = name.replacingOccurrences(of: " ", with: "-")
        let base = (clean as NSString).deletingPathExtension
        let fileExtension = (clean as NSString).pathExtension
        var candidate = folder.appendingPathComponent(clean)
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            let numbered = "\(base)-\(number)" + (fileExtension.isEmpty ? "" : ".\(fileExtension)")
            candidate = folder.appendingPathComponent(numbered)
            number += 1
        }
        return candidate
    }
}

/// Images shown in notes, read from disk once and kept at display size.
final class ImageStore {
    /// Longest side kept in memory: enough for a sharp image across the text column.
    static let maxPixelSize = 1600

    private var images: [String: NSImage] = [:]
    private var missing = Set<String>()

    /// The image a note links to as `link`, relative to `base` (the note's folder). Nil for
    /// remote images and for files that aren't there or aren't images.
    func image(for link: String, relativeTo base: URL?) -> NSImage? {
        guard let url = Self.fileURL(for: link, relativeTo: base) else { return nil }
        let key = url.path
        if let image = images[key] { return image }
        if missing.contains(key) { return nil }
        guard let image = Self.load(url) else {
            missing.insert(key)
            return nil
        }
        images[key] = image
        return image
    }

    /// Forgets `paths`, so they're read again. Returns whether any was in use.
    @discardableResult
    func invalidate(_ paths: Set<String>) -> Bool {
        var changed = false
        for path in paths {
            if images.removeValue(forKey: path) != nil { changed = true }
            if missing.remove(path) != nil { changed = true }
        }
        return changed
    }

    static func fileURL(for link: String, relativeTo base: URL?) -> URL? {
        var path = link
        if path.hasPrefix("<"), path.hasSuffix(">") { path = String(path.dropFirst().dropLast()) }
        if let url = URL(string: path), let scheme = url.scheme, scheme.count > 1 {
            return url.isFileURL ? url : nil
        }
        path = path.removingPercentEncoding ?? path
        guard !path.isEmpty else { return nil }
        if path.hasPrefix("/") { return URL(fileURLWithPath: path) }
        guard let base else { return nil }
        return base.appendingPathComponent(path).standardizedFileURL
    }

    private static func load(_ url: URL) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        // Points at 2 pixels each, so a Retina screenshot shows at the size it was taken.
        return NSImage(cgImage: image, size: NSSize(width: CGFloat(image.width) / 2, height: CGFloat(image.height) / 2))
    }
}
