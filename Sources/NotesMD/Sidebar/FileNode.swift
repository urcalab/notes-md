import Foundation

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

extension URL {
    /// The path as the file system spells it, symlinks resolved, the way FSEvents reports it.
    /// (`resolvingSymlinksInPath()` would turn /private/var into /var, which FSEvents never does.)
    /// For a path that doesn't exist yet, its parent is resolved instead.
    var canonical: URL {
        if let resolved = realpath(path, nil) {
            defer { free(resolved) }
            return URL(fileURLWithPath: String(cString: resolved))
        }
        let parent = deletingLastPathComponent()
        guard parent.path != path else { return self }
        return parent.canonical.appendingPathComponent(lastPathComponent)
    }

    /// Where this file ends up when `old` (this file or a folder above it) moves to `new`.
    /// Nil if the move doesn't affect it. All three are expected to be canonical paths.
    func moved(from old: URL, to new: URL) -> URL? {
        if path == old.path { return new }
        guard path.hasPrefix(old.path + "/") else { return nil }
        return URL(fileURLWithPath: new.path + path.dropFirst(old.path.count))
    }
}
