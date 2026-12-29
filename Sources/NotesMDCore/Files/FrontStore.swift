import Foundation

/// Synced manifest stored at `.notesmd/front.json` inside the repository.
/// Lists which repository files are shown on the "Front" (sorted by last updated time in the UI)
/// and which folder new notes are created in.
public struct FrontManifest: Codable, Equatable, Sendable {
    public var files: [String]
    public var defaultFolder: String

    public init(files: [String] = [], defaultFolder: String = "") {
        self.files = Self.normalizeFiles(files)
        self.defaultFolder = Self.normalizeFolder(defaultFolder)
    }

    public static func normalizePath(_ path: String) -> String {
        path
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
    }

    public static func normalizeFolder(_ folder: String) -> String {
        normalizePath(folder)
    }

    public static func normalizeFiles(_ files: [String]) -> [String] {
        Array(Set(files.map(normalizePath).filter { !$0.isEmpty })).sorted()
    }
}

/// An entry shown inside the Repository Browser (Settings › Browse Repository).
public struct RepoBrowseItem: Identifiable, Hashable, Sendable {
    public var url: URL
    public var relativePath: String
    public var name: String
    public var isDirectory: Bool
    public var isInFront: Bool
    public var modified: Date

    public var id: String { relativePath }
}

/// Reads, updates, seeds, and conflict-free merges `.notesmd/front.json` inside a repository.
public enum FrontStore {
    public static let directoryName = ".notesmd"
    public static let relativePath = ".notesmd/front.json"
    public static let initialSeedLimit = 10

    public static func manifestURL(in root: URL) -> URL {
        root.appendingPathComponent(relativePath)
    }

    public static func relativePath(of file: URL, in root: URL) -> String? {
        let base = root.canonical.path
        let path = file.canonical.path
        guard path.hasPrefix(base + "/") else { return nil }
        return FrontManifest.normalizePath(String(path.dropFirst(base.count + 1)))
    }

    /// Loads `.notesmd/front.json`. If it doesn't exist yet, returns a manifest seeded with
    /// the most recently modified notes in the repository (up to `initialSeedLimit`).
    public static func load(in root: URL) -> FrontManifest {
        let url = manifestURL(in: root)
        if let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode(FrontManifest.self, from: data) {
            return FrontManifest(files: decoded.files, defaultFolder: decoded.defaultFolder)
        }
        return seededManifest(in: root)
    }

    /// Creates `.notesmd/front.json` seeded with recent notes if it does not exist yet and the
    /// repository already contains notes. Returns the resulting manifest.
    @discardableResult
    public static func ensureInitialized(in root: URL) -> FrontManifest {
        let url = manifestURL(in: root)
        if FileManager.default.fileExists(atPath: url.path) {
            return load(in: root)
        }
        let seeded = seededManifest(in: root)
        if !seeded.files.isEmpty {
            try? save(seeded, in: root)
        }
        return seeded
    }

    public static func seededManifest(in root: URL, limit: Int = initialSeedLimit) -> FrontManifest {
        let notes = NoteIndex.allNotes(in: root)
            .compactMap { NoteIndex.summary(of: $0) }
            .sorted { $0.modified != $1.modified ? $0.modified > $1.modified : $0.title < $1.title }
        let paths = notes.prefix(limit).compactMap { relativePath(of: $0.url, in: root) }
        return FrontManifest(files: paths, defaultFolder: "")
    }

    public static func encode(_ manifest: FrontManifest) throws -> Data {
        let normalized = FrontManifest(files: manifest.files, defaultFolder: manifest.defaultFolder)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        var data = try encoder.encode(normalized)
        data.append(0x0A)
        return data
    }

    public static func save(_ manifest: FrontManifest, in root: URL) throws {
        let url = manifestURL(in: root)
        let data = try encode(manifest)
        if let existing = try? Data(contentsOf: url), existing == data { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    /// Ensures `file` is listed on the Front. Returns true if the manifest changed.
    @discardableResult
    public static func touch(_ file: URL, in root: URL) -> Bool {
        guard let rel = relativePath(of: file, in: root), !rel.isEmpty, rel != relativePath else { return false }
        return add(relativePath: rel, in: root)
    }

    @discardableResult
    public static func add(relativePath path: String, in root: URL) -> Bool {
        let normalized = FrontManifest.normalizePath(path)
        guard !normalized.isEmpty, normalized != relativePath else { return false }
        var manifest = load(in: root)
        guard !manifest.files.contains(normalized) else { return false }
        manifest.files.append(normalized)
        manifest.files = FrontManifest.normalizeFiles(manifest.files)
        try? save(manifest, in: root)
        return true
    }

    @discardableResult
    public static func remove(relativePath path: String, in root: URL) -> Bool {
        let normalized = FrontManifest.normalizePath(path)
        var manifest = load(in: root)
        let before = manifest.files.count
        manifest.files.removeAll { $0 == normalized }
        guard manifest.files.count != before else { return false }
        try? save(manifest, in: root)
        return true
    }

    @discardableResult
    public static func remove(_ file: URL, in root: URL) -> Bool {
        guard let rel = relativePath(of: file, in: root) else { return false }
        return remove(relativePath: rel, in: root)
    }

    @discardableResult
    public static func rename(from oldFile: URL, to newFile: URL, in root: URL) -> Bool {
        guard let oldRel = relativePath(of: oldFile, in: root),
              let newRel = relativePath(of: newFile, in: root),
              oldRel != newRel else { return false }
        var manifest = load(in: root)
        guard manifest.files.contains(oldRel) else { return false }
        manifest.files.removeAll { $0 == oldRel }
        manifest.files.append(newRel)
        manifest.files = FrontManifest.normalizeFiles(manifest.files)
        try? save(manifest, in: root)
        return true
    }

    public static func setDefaultFolder(_ folder: String, in root: URL) {
        var manifest = load(in: root)
        let normalized = FrontManifest.normalizeFolder(folder)
        guard manifest.defaultFolder != normalized else { return }
        manifest.defaultFolder = normalized
        try? save(manifest, in: root)
    }

    public static func defaultFolderURL(in root: URL) -> URL {
        let folder = load(in: root).defaultFolder
        guard !folder.isEmpty else { return root }
        return root.appendingPathComponent(folder)
    }

    /// Notes currently on the Front, sorted newest updated first.
    public static func frontNotes(in root: URL) -> [NoteSummary] {
        let manifest = load(in: root)
        var seen = Set<String>()
        var notes: [NoteSummary] = []
        for path in manifest.files where seen.insert(path).inserted {
            let url = root.appendingPathComponent(path)
            guard FileManager.default.fileExists(atPath: url.path),
                  let summary = NoteIndex.summary(of: url) else { continue }
            notes.append(summary)
        }
        notes.sort { $0.modified != $1.modified ? $0.modified > $1.modified : $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        return notes
    }

    /// All non-hidden subfolders in the repo (sorted relative paths, excluding `""`).
    public static func allFolders(in root: URL) -> [String] {
        let base = root.canonical.path
        guard let enumerator = FileManager.default.enumerator(
            at: root.canonical,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var folders: [String] = []
        for case let url as URL in enumerator {
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { continue }
            let path = url.canonical.path
            guard path.hasPrefix(base + "/") else { continue }
            let rel = FrontManifest.normalizePath(String(path.dropFirst(base.count + 1)))
            if !rel.isEmpty { folders.append(rel) }
        }
        return folders.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// Lists direct children (folders + text/note files) of `directory` inside `root` for the Repo Browser.
    public static func browseItems(in root: URL, directory: URL? = nil) -> [RepoBrowseItem] {
        let target = (directory ?? root).canonical
        let frontSet = Set(load(in: root).files)
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: target,
            includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        var items: [RepoBrowseItem] = []
        for url in urls {
            guard let rel = relativePath(of: url, in: root) else { continue }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
            let isDir = values?.isDirectory == true
            if !isDir && !isBrowsableFile(url) { continue }
            items.append(RepoBrowseItem(
                url: url.canonical,
                relativePath: rel,
                name: url.lastPathComponent,
                isDirectory: isDir,
                isInFront: !isDir && frontSet.contains(rel),
                modified: values?.contentModificationDate ?? .distantPast
            ))
        }
        items.sort { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        return items
    }

    /// Searches all browsable note/text files in `root` matching `query` (by path or text).
    public static func searchRepo(_ query: String, in root: URL) -> [RepoBrowseItem] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        let frontSet = Set(load(in: root).files)
        guard let enumerator = FileManager.default.enumerator(
            at: root.canonical,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var matches: [RepoBrowseItem] = []
        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey])
            guard values?.isRegularFile == true, isBrowsableFile(url),
                  let rel = relativePath(of: url, in: root) else { continue }
            let pathMatches = words.allSatisfy { rel.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
            let bodyMatches: Bool
            if pathMatches {
                bodyMatches = true
            } else if let text = try? String(contentsOf: url, encoding: .utf8) {
                bodyMatches = words.allSatisfy { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
            } else {
                bodyMatches = false
            }
            guard bodyMatches else { continue }
            matches.append(RepoBrowseItem(
                url: url.canonical,
                relativePath: rel,
                name: url.lastPathComponent,
                isDirectory: false,
                isInFront: frontSet.contains(rel),
                modified: values?.contentModificationDate ?? .distantPast
            ))
        }
        matches.sort { $0.modified > $1.modified }
        return matches
    }

    /// Conflict-free 3-way set merge for `.notesmd/front.json`.
    /// Additions on either side are kept; removals relative to `base` are respected unless re-added.
    public static func merge(base: Data?, ours: Data, theirs: Data) -> Data {
        let decoder = JSONDecoder()
        let baseManifest = base.flatMap { try? decoder.decode(FrontManifest.self, from: $0) }
        let ourManifest = (try? decoder.decode(FrontManifest.self, from: ours)) ?? FrontManifest()
        let theirManifest = (try? decoder.decode(FrontManifest.self, from: theirs)) ?? FrontManifest()

        let baseSet = Set(baseManifest?.files ?? [])
        let ourSet = Set(ourManifest.files)
        let theirSet = Set(theirManifest.files)

        let addedByUs = ourSet.subtracting(baseSet)
        let addedByThem = theirSet.subtracting(baseSet)
        let removedByUs = baseSet.subtracting(ourSet)
        let removedByThem = baseSet.subtracting(theirSet)

        var merged = baseSet
            .union(addedByUs)
            .union(addedByThem)
            .subtracting(removedByUs)
            .subtracting(removedByThem)
        // If one side added a file that didn't exist in base, always keep it.
        merged.formUnion(addedByUs)
        merged.formUnion(addedByThem)

        let baseFolder = baseManifest?.defaultFolder ?? ""
        let mergedFolder: String
        if ourManifest.defaultFolder != baseFolder {
            mergedFolder = ourManifest.defaultFolder
        } else {
            mergedFolder = theirManifest.defaultFolder
        }

        let result = FrontManifest(files: Array(merged), defaultFolder: mergedFolder)
        return (try? encode(result)) ?? theirs
    }

    private static let binaryExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "ico", "icns", "pdf", "zip",
        "tar", "gz", "mp3", "mp4", "mov", "wav", "a", "o", "dylib", "dmg", "pkg", "ttf", "otf", "woff", "woff2"
    ]

    public static func isBrowsableFile(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if NoteIndex.noteExtensions.contains(ext) { return true }
        return !binaryExtensions.contains(ext)
    }
}
