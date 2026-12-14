import Foundation

extension URL {
    /// The path as the file system spells it, symlinks resolved, the way FSEvents reports it.
    /// (`resolvingSymlinksInPath()` would turn /private/var into /var, which FSEvents never does.)
    /// For a path that doesn't exist yet, its parent is resolved instead.
    public var canonical: URL {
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
    public func moved(from old: URL, to new: URL) -> URL? {
        if path == old.path { return new }
        guard path.hasPrefix(old.path + "/") else { return nil }
        return URL(fileURLWithPath: new.path + path.dropFirst(old.path.count))
    }
}
