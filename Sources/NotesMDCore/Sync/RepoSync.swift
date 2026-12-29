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
    /// The hash this repository names its blobs with; local files are compared using the same one.
    private var format: GitBlob.Format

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
        format = GitBlob.Format(sha: state.commit ?? "")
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
        format = GitBlob.Format(sha: head)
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
                try await resolveBothChanged(path, base: b, local: l, remote: remote, into: &plan)
            }
        }

        // First GitHub: one commit with everything that changed here.
        var result = SyncResult()
        var newCommit = head
        // What both sides have in common: it grows as files are sent and written.
        var common = base
        for path in Set(remote.keys).union(local.keys).union(base.keys) where local[path] == remote[path]?.sha {
            common[path] = local[path]
        }
        var modes = remote.mapValues(\.mode)
        var changes: [String: String?] = [:]
        for (path, data) in plan.uploads {
            let sha = try await client.createBlob(data, in: repository)
            changes[path] = sha
            common[path] = sha
            modes[path] = modes[path] ?? "100644"
        }
        for path in plan.remoteDeletes where remote[path] != nil {
            changes[path] = .some(nil)
            common[path] = nil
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

        // GitHub now has our side of every merge and conflict, so from here those files only
        // have to come down, and new conflict copies too. Saving that before touching the folder,
        // and each file as it's written, lets a sync that iOS cuts short pick up where it left:
        // otherwise the next one would take what was already done for local edits.
        var ownBases: [String: Data] = [:]
        for (path, ours) in plan.ours {
            let sha = GitBlob.sha(of: ours, format: format)
            common[path] = sha
            ownBases[sha] = ours
        }
        for copy in plan.conflicts.values { common[copy] = base[copy] }
        state = State(commit: newCommit, files: common, modes: modes)
        try saveBases(for: common, extra: ownBases)
        try saveState()

        // Then the folder. A file edited while syncing is left alone, and what's saved about it
        // stays as it was, so the next sync sees the change on both sides and merges it.
        for (path, file) in plan.downloads {
            let data = try await client.blob(file.sha, in: repository)
            guard localSha(path) == local[path] else { continue }
            try write(data, to: path, date: commit.date)
            try record(data, at: path)
            result.changedLocally.insert(path)
        }
        for (path, data) in plan.localWrites {
            guard localSha(path) == local[path] else { continue }
            try write(data, to: path, date: nil)
            try record(data, at: path)
            result.changedLocally.insert(path)
        }
        for path in plan.localDeletes {
            guard localSha(path) == local[path] else { continue }
            try? FileManager.default.removeItem(at: url(path))
            removeEmptyFolders(above: path)
            try record(nil, at: path)
            result.changedLocally.insert(path)
        }
        result.conflicts = plan.conflicts

        try saveBases(for: state.files, extra: ownBases)
        return result
    }

    private struct Plan {
        var uploads: [String: Data] = [:]
        var remoteDeletes = Set<String>()
        var downloads: [String: GitHubClient.RemoteFile] = [:]
        var localDeletes = Set<String>()
        /// Local files to replace with merged text, or to create as conflict copies.
        var localWrites: [String: Data] = [:]
        /// For files changed on both sides, the local version: merged, or kept in a copy.
        var ours: [String: Data] = [:]
        var conflicts: [String: String] = [:]
    }

    private func resolveBothChanged(_ path: String, base: String?, local: String?, remote files: [String: GitHubClient.RemoteFile], into plan: inout Plan) async throws {
        let remote = files[path]
        guard let local else {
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
        if path == FrontStore.relativePath {
            let theirsData = try await client.blob(remote.sha, in: repository)
            let baseData: Data?
            if let base {
                let baseURL = basesFolder.appendingPathComponent(base)
                if let cached = try? Data(contentsOf: baseURL) {
                    baseData = cached
                } else {
                    baseData = try? await client.blob(base, in: repository)
                }
            } else {
                baseData = nil
            }
            let merged = FrontStore.merge(base: baseData, ours: ours, theirs: theirsData)
            if GitBlob.sha(of: merged, format: format) != remote.sha { plan.uploads[path] = merged }
            plan.localWrites[path] = merged
            plan.ours[path] = ours
            return
        }
        if Self.isText(path), ours.count <= Self.maxMergeSize, remote.size <= Self.maxMergeSize,
           let oursText = String(data: ours, encoding: .utf8),
           let baseString = try await baseText(base) {
            let theirsData = try await client.blob(remote.sha, in: repository)
            if let theirs = String(data: theirsData, encoding: .utf8),
               let merged = Merge3.merge(base: baseString, ours: oursText, theirs: theirs) {
                let data = Data(merged.utf8)
                if GitBlob.sha(of: data, format: format) != remote.sha { plan.uploads[path] = data }
                plan.localWrites[path] = data
                plan.ours[path] = ours
                return
            }
        }
        // The same lines changed: GitHub's version stays, ours goes to a copy next to it.
        let copy = conflictCopyPath(for: path, holding: local, remote: files)
        if files[copy] == nil {
            plan.uploads[copy] = ours
            plan.localWrites[copy] = ours
        }
        plan.ours[path] = ours
        plan.downloads[path] = remote
        plan.conflicts[path] = copy
    }

    /// "notes/ideas.md" → "notes/ideas (iPhone conflict).md", numbered if that's taken here or on
    /// GitHub. A copy on GitHub that already holds the same version (`sha`) is used as it is.
    private func conflictCopyPath(for path: String, holding sha: String, remote: [String: GitHubClient.RemoteFile]) -> String {
        let directory = (path as NSString).deletingLastPathComponent
        let name = (path as NSString).lastPathComponent
        let base = (name as NSString).deletingPathExtension
        let fileExtension = (name as NSString).pathExtension
        var number = 1
        while true {
            let suffix = number == 1 ? " (\(deviceName) conflict)" : " (\(deviceName) conflict \(number))"
            let candidate = base + suffix + (fileExtension.isEmpty ? "" : ".\(fileExtension)")
            let full = directory.isEmpty ? candidate : directory + "/" + candidate
            if remote[full]?.sha == sha, state.files[full] == nil { return full }
            if remote[full] == nil, !FileManager.default.fileExists(atPath: url(full).path), state.files[full] == nil { return full }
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
            files[path] = GitBlob.sha(of: try Data(contentsOf: file), format: format)
        }
        if let scanError { throw scanError }
        let manifestFile = directory.appendingPathComponent(FrontStore.relativePath)
        if FileManager.default.fileExists(atPath: manifestFile.path),
           let data = try? Data(contentsOf: manifestFile), data.count <= Self.maxFileSize {
            files[FrontStore.relativePath] = GitBlob.sha(of: data, format: format)
        }
        return files
    }

    private func localSha(_ path: String) -> String? {
        (try? Data(contentsOf: url(path))).map { GitBlob.sha(of: $0, format: format) }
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

    /// Saves that both sides now have `data` at `path` (nil: neither has the file).
    private func record(_ data: Data?, at path: String) throws {
        let sha = data.map { GitBlob.sha(of: $0, format: format) }
        if let data, let sha, Self.isText(path), data.count <= Self.maxMergeSize {
            try data.write(to: basesFolder.appendingPathComponent(sha), options: .atomic)
        }
        state.files[path] = sha
        try saveState()
    }

    /// Keeps the synced text of each text file (named by its blob SHA), to merge with later.
    /// `extra` holds the texts, by SHA, that may not be in the folder anymore.
    private func saveBases(for files: [String: String], extra: [String: Data]) throws {
        let wanted = Set(files.filter { Self.isText($0.key) }.values)
        var existing = Set((try? FileManager.default.contentsOfDirectory(atPath: basesFolder.path)) ?? [])
        for (sha, data) in extra where wanted.contains(sha) && !existing.contains(sha) {
            try data.write(to: basesFolder.appendingPathComponent(sha), options: .atomic)
            existing.insert(sha)
        }
        for sha in existing.subtracting(wanted) {
            try? FileManager.default.removeItem(at: basesFolder.appendingPathComponent(sha))
        }
        for (path, sha) in files where Self.isText(path) && !existing.contains(sha) {
            guard let data = try? Data(contentsOf: url(path)), data.count <= Self.maxMergeSize,
                  GitBlob.sha(of: data, format: format) == sha else { continue }
            try data.write(to: basesFolder.appendingPathComponent(sha), options: .atomic)
        }
    }

    /// The text both sides started from: empty if the file is new on both, and from GitHub if
    /// the copy kept here is missing. Nil if there's none to merge with.
    private func baseText(_ sha: String?) async throws -> String? {
        guard let sha else { return "" }
        if let data = try? Data(contentsOf: basesFolder.appendingPathComponent(sha)) { return String(data: data, encoding: .utf8) }
        do {
            return String(data: try await client.blob(sha, in: repository), encoding: .utf8)
        } catch GitHubError.notFound {
            return nil
        }
    }

    // MARK: Rules

    static func isSynced(_ path: String) -> Bool {
        if path == FrontStore.relativePath { return true }
        return !path.split(separator: "/").contains { $0.hasPrefix(".") }
    }

    static func isText(_ path: String) -> Bool {
        if path == FrontStore.relativePath { return true }
        return ["md", "markdown", "mdown", "mkd", "mdx", "txt", "text"].contains((path as NSString).pathExtension.lowercased())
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
