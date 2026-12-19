import Foundation
import NotesMDCore

/// A file or folder in the sidebar. A folder reads its contents the first time they're needed.
final class FileNode {
    let url: URL
    let isDirectory: Bool
    private(set) weak var parent: FileNode?
    private var loadedChildren: [FileNode]?

    init(url: URL, isDirectory: Bool, parent: FileNode?) {
        self.url = url
        self.isDirectory = isDirectory
        self.parent = parent
    }

    var name: String { url.lastPathComponent }
    var isLoaded: Bool { loadedChildren != nil }

    var children: [FileNode] {
        if let loadedChildren { return loadedChildren }
        let children = Self.contents(of: url).map { FileNode(url: $0.url, isDirectory: $0.isDirectory, parent: self) }
        loadedChildren = children
        return children
    }

    static func moveDestination(for source: URL, into folder: URL, under root: URL) -> URL? {
        let parent = source.deletingLastPathComponent()
        guard folder.path == folder.canonical.path, source.path.hasPrefix(root.path + "/"),
              parent.path == parent.canonical.path,
              folder.path == root.path || folder.path.hasPrefix(root.path + "/"),
              parent.path != folder.path,
              folder.path != source.path, !folder.path.hasPrefix(source.path + "/") else { return nil }
        let destination = URL(fileURLWithPath: folder.path + "/" + source.lastPathComponent)
        guard !FileManager.default.fileExists(atPath: destination.path) else { return nil }
        return destination
    }

    /// Visible entries of a folder: folders first, then files, in Finder order.
    /// Hidden files are skipped and packages (like .app) count as files.
    static func contents(of directory: URL) -> [(url: URL, isDirectory: Bool)] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey]
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles]
        ) else { return [] }
        return urls
            .map { url in
                let values = try? url.resourceValues(forKeys: Set(keys))
                return (url, (values?.isDirectory ?? false) && !(values?.isPackage ?? false))
            }
            .sorted { a, b in
                if a.1 != b.1 { return a.1 }
                return a.0.lastPathComponent.localizedStandardCompare(b.0.lastPathComponent) == .orderedAscending
            }
    }
}
