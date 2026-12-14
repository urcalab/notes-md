import Foundation
import NotesMDCore

/// How a file differs from the last commit, as `git status` reports it.
enum GitChange: Int, Comparable, Sendable {
    // Ordered by how much each matters when a folder holds several kinds.
    case untracked, added, renamed, deleted, modified, conflicted

    static func < (lhs: GitChange, rhs: GitChange) -> Bool { lhs.rawValue < rhs.rawValue }

    var letter: String {
        switch self {
        case .untracked: "U"
        case .added: "A"
        case .renamed: "R"
        case .deleted: "D"
        case .modified: "M"
        case .conflicted: "C"
        }
    }

    var label: String {
        switch self {
        case .untracked: "Untracked"
        case .added: "Added"
        case .renamed: "Renamed"
        case .deleted: "Deleted"
        case .modified: "Modified"
        case .conflicted: "Conflict"
        }
    }
}

/// The result of `git status` for the open folder.
struct GitStatus: Equatable, Sendable {
    var branch: String?
    var ahead = 0
    var behind = 0
    /// Changed files by absolute path. An untracked folder appears once, as the folder.
    private(set) var changes: [String: GitChange] = [:]
    private var untrackedFolders = Set<String>()
    /// For renamed files: the path they had in the last commit.
    private var originalPaths: [String: String] = [:]
    /// The most significant change inside each folder that holds changes.
    private var folderChanges: [String: GitChange] = [:]

    var changedPaths: [String] { changes.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending } }
    var isEmpty: Bool { changes.isEmpty }

    /// The change of a file, including files inside untracked folders.
    func change(at path: String) -> GitChange? {
        if let change = changes[path] { return change }
        var folder = (path as NSString).deletingLastPathComponent
        while folder.count > 1 {
            if untrackedFolders.contains(folder) { return .untracked }
            folder = (folder as NSString).deletingLastPathComponent
        }
        return nil
    }

    /// The path a renamed file had in the last commit.
    func originalPath(of path: String) -> String? {
        originalPaths[path]
    }

    /// Whether an untracked entry is a whole folder (git lists it once, as the folder).
    func isUntrackedFolder(_ path: String) -> Bool {
        untrackedFolders.contains(path)
    }

    /// The most significant change inside a folder, or nil if it holds none.
    func folderChange(at path: String) -> GitChange? {
        folderChanges[path] ?? (untrackedFolders.contains(path) ? .untracked : change(at: path))
    }

    /// Parses `git status --porcelain=v1 -z -b`. Paths in the output are relative to `root`.
    static func parse(_ output: Data, root: String) -> GitStatus {
        var status = GitStatus()
        let fields = output.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
        var index = 0
        while index < fields.count {
            let field = fields[index]
            index += 1
            if field.hasPrefix("## ") {
                status.parseBranch(String(field.dropFirst(3)))
                continue
            }
            let characters = Array(field)
            guard characters.count > 3 else { continue }
            let x = characters[0], y = characters[1]
            var original: String?
            if x == "R" || x == "C", index < fields.count {  // the original path follows
                original = root + "/" + fields[index]
                index += 1
            }
            let change: GitChange
            switch (x, y) {
            case ("?", "?"): change = .untracked
            case ("!", "!"): continue
            case ("U", _), (_, "U"), ("A", "A"), ("D", "D"): change = .conflicted
            case ("D", _), (_, "D"): change = .deleted
            case ("A", _): change = .added
            case ("R", _), ("C", _): change = .renamed
            default: change = .modified
            }
            var path = root + "/" + String(characters[3...])
            if path.hasSuffix("/") {
                path.removeLast()
                status.untrackedFolders.insert(path)
            }
            status.changes[path] = change
            if change == .renamed, let original { status.originalPaths[path] = original }
            var folder = (path as NSString).deletingLastPathComponent
            while folder.count >= root.count, folder.hasPrefix(root) {
                status.folderChanges[folder] = max(status.folderChanges[folder] ?? change, change)
                folder = (folder as NSString).deletingLastPathComponent
            }
        }
        return status
    }

    private mutating func parseBranch(_ line: String) {
        if line.hasPrefix("No commits yet on ") {
            branch = String(line.dropFirst("No commits yet on ".count))
            return
        }
        if line.hasPrefix("HEAD (no branch)") {
            branch = "HEAD"
            return
        }
        let name = line.components(separatedBy: "...").first?.components(separatedBy: " [").first ?? line
        branch = name.trimmingCharacters(in: .whitespaces)
        if let open = line.range(of: " ["), let close = line.range(of: "]", range: open.upperBound..<line.endIndex) {
            for part in line[open.upperBound..<close.lowerBound].components(separatedBy: ", ") {
                let words = part.split(separator: " ")
                guard words.count == 2, let count = Int(words[1]) else { continue }
                if words[0] == "ahead" { ahead = count }
                if words[0] == "behind" { behind = count }
            }
        }
    }
}

/// A Git work tree, read with the `git` command line tool.
struct GitRepository: Equatable, Sendable {
    let root: URL
    let gitDirectory: URL

    /// The repository that holds `folder`, if any.
    static func find(for folder: URL) async -> GitRepository? {
        guard let output = try? await Git.run(["rev-parse", "--show-toplevel", "--absolute-git-dir"], in: folder) else {
            return nil
        }
        let lines = String(decoding: output, as: UTF8.self).split(separator: "\n").map(String.init)
        guard lines.count >= 2 else { return nil }
        return GitRepository(
            root: URL(fileURLWithPath: lines[0]).canonical,
            gitDirectory: URL(fileURLWithPath: lines[1]).canonical
        )
    }

    /// Changes under `folder` (which is inside this repository).
    func status(of folder: URL) async throws -> GitStatus {
        let output = try await Git.run(
            ["status", "--porcelain=v1", "-z", "-b", "--untracked-files=normal", "--", "."],
            in: folder
        )
        return GitStatus.parse(output, root: root.path)
    }

    func headCommit() async -> String? {
        guard let output = try? await Git.run(["rev-parse", "-q", "--verify", "HEAD"], in: root) else { return nil }
        return String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Puts files back as they are in the last commit, in both the index and the work tree.
    /// Files that aren't in the last commit are removed from both.
    func restoreFromLastCommit(_ files: [URL]) async throws {
        _ = try await Git.run(["--literal-pathspecs", "restore", "--source=HEAD", "--staged", "--worktree", "--"] + relativePaths(files), in: root)
    }

    /// Takes newly added files out of the index. They stay on disk, untracked.
    func unstageNewFiles(_ files: [URL]) async throws {
        _ = try await Git.run(["--literal-pathspecs", "rm", "--cached", "-r", "-q", "--"] + relativePaths(files), in: root)
    }

    private func relativePaths(_ files: [URL]) -> [String] {
        files.map { file in
            let path = file.canonical.path
            return path.hasPrefix(root.path + "/") ? String(path.dropFirst(root.path.count + 1)) : path
        }
    }

    /// The file as it is in the last commit, or nil if it isn't there (or isn't UTF-8 text).
    func committedText(of file: URL) async -> String? {
        let path = file.canonical.path
        guard path.hasPrefix(root.path + "/") else { return nil }
        let relative = String(path.dropFirst(root.path.count + 1))
        guard let output = try? await Git.run(["show", "HEAD:\(relative)"], in: root) else { return nil }
        return String(data: output, encoding: .utf8)
    }
}

enum Git {
    struct Failure: LocalizedError {
        let status: Int32
        var message = ""

        var errorDescription: String? {
            message.isEmpty ? "Git failed (exit status \(status))." : message
        }
    }

    /// The git binary: Homebrew's if installed, else the one from Xcode's command line tools.
    static let executable: URL? = ["/opt/homebrew/bin/git", "/usr/local/bin/git", "/usr/bin/git"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }
        .map { URL(fileURLWithPath: $0) }

    /// Runs git off the main thread and returns its standard output.
    static func run(_ arguments: [String], in directory: URL, environment extra: [String: String] = [:]) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try runNow(arguments, in: directory, environment: extra) })
            }
        }
    }

    private static func runNow(_ arguments: [String], in directory: URL, environment extra: [String: String]) throws -> Data {
        guard let executable else { throw Failure(status: -1) }
        let process = Process()
        process.executableURL = executable
        // Never take index.lock just to read: reading status must not change the repository (or
        // wake our own file watcher), and must not get in the way of git commands run elsewhere.
        // Commands that do change it (restore, rm) still take the lock they need.
        process.arguments = ["--no-optional-locks", "-c", "core.quotepath=off"] + arguments
        process.currentDirectoryURL = directory
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment.merge(extra) { $1 }
        process.environment = environment
        let output = Pipe()
        let errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        try process.run()
        // Collect standard error as it comes, so neither pipe can fill up and block git.
        let errorData = LockedData()
        errors.fileHandleForReading.readabilityHandler = { handle in errorData.append(handle.availableData) }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        errors.fileHandleForReading.readabilityHandler = nil
        errorData.append(errors.fileHandleForReading.readDataToEndOfFile())
        guard process.terminationStatus == 0 else {
            let message = String(decoding: errorData.value, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure(status: process.terminationStatus, message: message)
        }
        return data
    }
}

/// Bytes appended from another thread.
private final class LockedData: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func append(_ more: Data) {
        lock.lock()
        data.append(more)
        lock.unlock()
    }

    var value: Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}
