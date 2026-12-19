import Foundation

/// What a sync did, for the app to refresh what it shows.
public struct SyncResult: Sendable, Equatable {
    /// Local files written or removed because of changes on GitHub (paths relative to the folder).
    public var changedLocally: Set<String> = []
    /// Files sent to GitHub.
    public var uploaded: Set<String> = []
    /// Copies made because both sides changed the same lines: original path to the copy's path.
    public var conflicts: [String: String] = [:]
    /// The commit made on GitHub, if there was something to send.
    public var commit: String?
}

/// Keeps a local folder and a GitHub repository's branch in step, in both directions.
///
/// It remembers, for every file, the Git blob it had at the last sync (the base). A file whose
/// local blob differs from the base changed here; one whose blob on GitHub differs changed
/// there. Changes on one side are copied to the other; text changed on both sides is merged
/// line by line, and when both changed the same lines the local version is kept as a copy next
/// to it ("ideas (iPhone conflict).md"), so nothing is ever lost.
///
/// Files and folders whose name starts with a dot, and files over `maxFileSize`, stay on GitHub
/// and aren't touched.
public actor RepoSync {
    public nonisolated let repository: GitHubRepository
    public nonisolated let folder: URL
    public nonisolated let deviceName: String
    private let client: GitHubClient
    private let stateFolder: URL
    private var state: State

    public static let maxFileSize = 20 * 1024 * 1024
    /// Text files up to this size are kept as bases for merging.
    static let maxMergeSize = 2 * 1024 * 1024

    struct State: Codable, Equatable {
        var commit: String?
        var files: [String: String] = [:]
        var modes: [String: String] = [:]
    }

    /// `folder` holds the files; `stateFolder` (outside it) holds what the last sync saw.
    public init(repository: GitHubRepository, folder: URL, stateFolder: URL, client: GitHubClient, deviceName: String) {
        self.repository = repository
        self.folder = folder
        self.stateFolder = stateFolder
        self.client = client
        self.deviceName = deviceName
        let saved = try? Data(contentsOf: stateFolder.appendingPathComponent("state.json"))
        state = saved.flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? State()
    }

    public var lastCommit: String? { state.commit }

    // MARK: Sync

    /// Skips the network when the local files still match the last sync.
    public func syncLocalChanges() async throws -> SyncResult? {
        if state.files.isEmpty, !FileManager.default.fileExists(atPath: folder.path) { return nil }
        guard try scanLocalFiles() != state.files else { return nil }
        return try await sync()
    }

    public func sync() async throws -> SyncResult {
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: basesFolder, withIntermediateDirectories: true)
        var attempt = 0
        while true {
            try Task.checkCancellation()
            attempt += 1
            do {
                return try await syncOnce()
            } catch GitHubError.notFastForward where attempt < 4 {
                // Someone pushed while we were working: start over from the new commit.
                continue
            }
        }
    }

    private func syncOnce() async throws -> SyncResult {
        let branch = repository.defaultBranch
        let head = try await client.head(of: repository, branch: branch)
        let commit = try await client.commit(head, in: repository)
        let remote = try await client.files(inTree: commit.tree, of: repository)
            .filter { Self.isSynced($0.key) && $0.value.size <= Self.maxFileSize }
        let local = try scanLocalFiles()
        let base = state.files

        var plan = Plan()
        for path in Set(remote.keys).union(local.keys).union(base.keys).sorted() {
            let b = base[path], l = local[path], r = remote[path]?.sha
            switch (l != b, r != b) {
            case (false, false):
                break
            case (true, false):
                if l == nil { plan.remoteDeletes.insert(path) } else { plan.uploads[path] = try read(path) }
            case (false, true):
                if let file = remote[path] { plan.downloads[path] = file } else { plan.localDeletes.insert(path) }
            case (true, true):
                try await resolveBothChanged(path, base: b, local: l, remote: remote[path], into: &plan)
            }
        }

        // First GitHub: one commit with everything that changed here.
        var result = SyncResult()
        var newCommit = head
        var files = remote.mapValues(\.sha)
        var modes = remote.mapValues(\.mode)
        var changes: [String: String?] = [:]
        for (path, data) in plan.uploads {
            let sha = try await client.createBlob(data, in: repository)
            changes[path] = sha
            files[path] = sha
            modes[path] = modes[path] ?? "100644"
        }
        for path in plan.remoteDeletes where remote[path] != nil {
            changes[path] = .some(nil)
            files[path] = nil
            modes[path] = nil
        }
        if !changes.isEmpty {
            let tree = try await client.createTree(base: commit.tree, changes: changes, in: repository)
            let message = Self.commitMessage(uploads: Set(plan.uploads.keys), deletes: plan.remoteDeletes, remote: remote, device: deviceName)
            newCommit = try await client.createCommit(message: message, tree: tree, parent: head, in: repository)
            try await client.updateBranch(branch, to: newCommit, in: repository)
            result.commit = newCommit
            result.uploaded = Set(changes.keys)
        }

        // Then the folder. A file edited while syncing is left alone, and its base stays what it
        // was, so the next sync sees the change on both sides and merges it.
        var extraBases: [String: Data] = [:]
        for (path, file) in plan.downloads {
            let data = try await client.blob(file.sha, in: repository)
            guard localSha(path) == local[path] else { files[path] = base[path]; continue }
            try write(data, to: path, date: commit.date)
            result.changedLocally.insert(path)
        }
        for (path, data) in plan.localWrites {
            guard localSha(path) == local[path] else {
                // Merged on GitHub, but the local file moved on: merge from what we sent next time.
                if let ours = plan.mergedFrom[path] {
                    files[path] = GitBlob.sha(of: ours)
                    extraBases[path] = ours
                }
                continue
            }
            try write(data, to: path, date: nil)
            result.changedLocally.insert(path)
        }
        for path in plan.localDeletes {
            guard localSha(path) == local[path] else { files[path] = base[path] ?? nil; continue }
            try? FileManager.default.removeItem(at: url(path))
            removeEmptyFolders(above: path)
            result.changedLocally.insert(path)
        }
        result.conflicts = plan.conflicts

        state = State(commit: newCommit, files: files, modes: modes)
        try saveState()
        try saveBases(for: files, extra: extraBases)
        return result
    }

    private struct Plan {
        var uploads: [String: Data] = [:]
        var remoteDeletes = Set<String>()
        var downloads: [String: GitHubClient.RemoteFile] = [:]
        var localDeletes = Set<String>()
        /// Local files to replace with merged text, or to create as conflict copies.
        var localWrites: [String: Data] = [:]
        /// For merged files, the local text the merge started from.
        var mergedFrom: [String: Data] = [:]
        var conflicts: [String: String] = [:]
    }

    private func resolveBothChanged(_ path: String, base: String?, local: String?, remote: GitHubClient.RemoteFile?, into plan: inout Plan) async throws {
        guard local != nil else {
            // Deleted here, changed there: keep their changes.
            if let remote { plan.downloads[path] = remote }
            return
        }
        guard let remote else {
            // Changed here, deleted there: keep ours.
            plan.uploads[path] = try read(path)
            return
        }
        if local == remote.sha { return }
        let ours = try read(path)
        if Self.isText(path), ours.count <= Self.maxMergeSize, remote.size <= Self.maxMergeSize,
           let oursText = String(data: ours, encoding: .utf8),
           let baseString = base == nil ? "" : base.flatMap(baseText(_:)) {
            let theirsData = try await client.blob(remote.sha, in: repository)
            if let theirs = String(data: theirsData, encoding: .utf8),
               let merged = Merge3.merge(base: baseString, ours: oursText, theirs: theirs) {
                let data = Data(merged.utf8)
                if GitBlob.sha(of: data) != remote.sha { plan.uploads[path] = data }
                plan.localWrites[path] = data
                plan.mergedFrom[path] = ours
                return
            }
        }
        conflict(path, ours: ours, remote: remote, into: &plan)
    }

    private func conflict(_ path: String, ours: Data, remote: GitHubClient.RemoteFile, into plan: inout Plan) {
        let copy = conflictCopyPath(for: path)
        plan.uploads[copy] = ours
        plan.localWrites[copy] = ours
        plan.downloads[path] = remote
        plan.conflicts[path] = copy
    }

    /// "notes/ideas.md" → "notes/ideas (iPhone conflict).md", numbered if that's taken.
    func conflictCopyPath(for path: String) -> String {
        let directory = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        let base = (name as NSString).deletingPathExtension
        let fileExtension = (name as NSString).pathExtension
        var number = 1
        while true {
            let suffix = number == 1 ? " (\(deviceName) conflict)" : " (\(deviceName) conflict \(number))"
            let candidate = base + suffix + (fileExtension.isEmpty ? "" : ".\(fileExtension)")
            let full = directory.isEmpty ? candidate : directory + "/" + candidate
            if !FileManager.default.fileExists(atPath: url(full).path), state.files[full] == nil { return full }
            number += 1
        }
    }

    // MARK: Local files

    private var basesFolder: URL { stateFolder.appendingPathComponent("bases") }

    private func url(_ path: String) -> URL {
        folder.appendingPathComponent(path)
    }

    /// Blob SHAs of the local files that take part in sync.
    private func scanLocalFiles() throws -> [String: String] {
        var files: [String: String] = [:]
        var scanError: Error?
        let directory = folder.canonical
        let prefix = directory.path + "/"
        guard let enumerator = FileManager.default.enumerator(
            at: directory, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey], options: [.skipsHiddenFiles],
            errorHandler: { _, error in
                scanError = error
                return false
            }
        ) else { throw CocoaError(.fileReadUnknown, userInfo: [NSURLErrorKey: directory]) }
        for case let file as URL in enumerator {
            try Task.checkCancellation()
            let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true, (values.fileSize ?? 0) <= Self.maxFileSize else { continue }
            let path = String(file.canonical.path.dropFirst(prefix.count))
            guard Self.isSynced(path) else { continue }
            files[path] = GitBlob.sha(of: try Data(contentsOf: file))
        }
        if let scanError { throw scanError }
        return files
    }

    private func localSha(_ path: String) -> String? {
        (try? Data(contentsOf: url(path))).map(GitBlob.sha(of:))
    }

    private func read(_ path: String) throws -> Data {
        try Data(contentsOf: url(path))
    }

    private func write(_ data: Data, to path: String, date: Date?) throws {
        let file = url(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
        if let date { try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path) }
    }

    private func removeEmptyFolders(above path: String) {
        var directory = (path as NSString).deletingLastPathComponent
        while !directory.isEmpty {
            let folderURL = url(directory)
            guard let contents = try? FileManager.default.contentsOfDirectory(atPath: folderURL.path),
                  contents.allSatisfy({ $0 == ".DS_Store" }) else { return }
            try? FileManager.default.removeItem(at: folderURL)
            directory = (directory as NSString).deletingLastPathComponent
        }
    }

    // MARK: State and bases

    private func saveState() throws {
        try FileManager.default.createDirectory(at: stateFolder, withIntermediateDirectories: true)
        try JSONEncoder().encode(state).write(to: stateFolder.appendingPathComponent("state.json"), options: .atomic)
    }

    /// Keeps the synced text of each text file (named by its blob SHA), to merge with later.
    private func saveBases(for files: [String: String], extra: [String: Data]) throws {
        let wanted = Set(files.filter { Self.isText($0.key) }.values)
        var existing = Set((try? FileManager.default.contentsOfDirectory(atPath: basesFolder.path)) ?? [])
        for data in extra.values {
            let sha = GitBlob.sha(of: data)
            try data.write(to: basesFolder.appendingPathComponent(sha), options: .atomic)
            existing.insert(sha)
        }
        for sha in existing.subtracting(wanted) {
            try? FileManager.default.removeItem(at: basesFolder.appendingPathComponent(sha))
        }
        for (path, sha) in files where Self.isText(path) && !existing.contains(sha) {
            guard let data = try? Data(contentsOf: url(path)), data.count <= Self.maxMergeSize, GitBlob.sha(of: data) == sha else { continue }
            try data.write(to: basesFolder.appendingPathComponent(sha), options: .atomic)
        }
    }

    private func baseText(_ sha: String) -> String? {
        (try? Data(contentsOf: basesFolder.appendingPathComponent(sha))).flatMap { String(data: $0, encoding: .utf8) }
    }

    // MARK: Rules

    static func isSynced(_ path: String) -> Bool {
        !path.split(separator: "/").contains { $0.hasPrefix(".") }
    }

    static func isText(_ path: String) -> Bool {
        ["md", "markdown", "mdown", "mkd", "mdx", "txt", "text"].contains((path as NSString).pathExtension.lowercased())
    }

    static func commitMessage(uploads: Set<String>, deletes: Set<String>, remote: [String: GitHubClient.RemoteFile], device: String) -> String {
        let all = uploads.union(deletes)
        if all.count == 1, let path = all.first {
            let verb = deletes.contains(path) ? "Delete" : (remote[path] == nil ? "Add" : "Update")
            return "\(verb) \((path as NSString).lastPathComponent) from \(device)"
        }
        return "Update \(all.count) files from \(device)"
    }
}
