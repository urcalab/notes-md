import Foundation
import NotesMDCore

/// Keeps a repository and its upstream branch in step, with the git on this Mac: commits what
/// changed, brings in what's new on GitHub and pushes. Meant for notes, so it never stops to ask:
/// when both sides changed the same lines, the version from GitHub stays in the file and this
/// Mac's goes to a copy next to it ("ideas (Mac conflict).md"), like the iOS app does.
enum GitSync {
    struct Outcome: Equatable {
        var committed = false
        var pulled = false
        var pushed = false
        /// Files that had to be kept as conflict copies, by their copy's path.
        var conflictCopies: [String] = []
    }

    static let device = "Mac"

    /// The upstream branch (like "origin/main"), or nil if the branch doesn't track one.
    static func upstream(in root: URL) async -> String? {
        guard let output = try? await Git.run(["rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}"], in: root) else { return nil }
        let name = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }

    static func sync(_ root: URL) async throws -> Outcome {
        guard let upstream = await upstream(in: root) else {
            throw AppError("this branch doesn’t track a branch on GitHub. Push it once with `git push -u`.")
        }
        let gitDirectory = try await text(["rev-parse", "--absolute-git-dir"], in: root)
        for marker in ["MERGE_HEAD", "rebase-merge", "rebase-apply", "CHERRY_PICK_HEAD"]
        where FileManager.default.fileExists(atPath: gitDirectory + "/" + marker) {
            throw AppError("a merge or rebase is in progress. Finish it in Git first.")
        }
        let remote = String(upstream.prefix { $0 != "/" })
        var outcome = Outcome()
        outcome.committed = try await commitChanges(in: root)

        for attempt in 1...3 {
            try await network(["fetch", "-q", remote], in: root)
            if try await counts(in: root).behind > 0 {
                outcome.conflictCopies += try await integrate(upstream, in: root)
                outcome.pulled = true
            }
            guard try await counts(in: root).ahead > 0 else { return outcome }
            do {
                try await network(["push", "-q", remote, "HEAD"], in: root)
                outcome.pushed = true
                return outcome
            } catch where attempt < 3 {
                continue  // someone pushed meanwhile: fetch again and retry
            }
        }
        return outcome
    }

    // MARK: Steps

    /// Commits every change in the work tree. Returns whether there was anything to commit.
    private static func commitChanges(in root: URL) async throws -> Bool {
        try await run(["add", "-A"], in: root)
        let staged = try await text(["diff", "--cached", "--name-status", "-z"], in: root)
        guard !staged.isEmpty else { return false }
        try await run(["commit", "-q", "--no-verify", "-m", commitMessage(nameStatus: staged)], in: root)
        return true
    }

    /// Commits ahead of and behind the upstream.
    private static func counts(in root: URL) async throws -> (ahead: Int, behind: Int) {
        let numbers = try await text(["rev-list", "--left-right", "--count", "HEAD...@{u}"], in: root)
            .split(whereSeparator: \.isWhitespace).compactMap { Int($0) }
        guard numbers.count == 2 else { return (0, 0) }
        return (numbers[0], numbers[1])
    }

    /// Brings in the upstream's commits: replays ours on top when they apply cleanly, merges
    /// otherwise, and turns each conflict into a copy. Returns the copies made.
    private static func integrate(_ upstream: String, in root: URL) async throws -> [String] {
        if (try? await run(["rebase", "-q", "--no-autostash", upstream], in: root)) != nil { return [] }
        _ = try? await run(["rebase", "--abort"], in: root)
        if (try? await run(["merge", "-q", "--no-edit", "--no-verify", upstream], in: root)) != nil { return [] }

        let conflicted = try await text(["diff", "--name-only", "--diff-filter=U", "-z"], in: root)
            .split(separator: "\0").map(String.init)
        guard !conflicted.isEmpty else {
            _ = try? await run(["merge", "--abort"], in: root)
            throw AppError("Git couldn’t merge the changes from GitHub.")
        }
        var copies: [String] = []
        for path in conflicted {
            let file = root.appendingPathComponent(path)
            let ours = try? await Git.run(["show", ":2:\(path)"], in: root)
            let theirs = try? await Git.run(["show", ":3:\(path)"], in: root)
            if path == FrontStore.relativePath, let ours, let theirs {
                let base = try? await Git.run(["show", ":1:\(path)"], in: root)
                let merged = FrontStore.merge(base: base, ours: ours, theirs: theirs)
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try merged.write(to: file, options: .atomic)
                continue
            }
            if let theirs {
                try theirs.write(to: file, options: .atomic)
            } else {
                try? FileManager.default.removeItem(at: file)
            }
            if let ours {
                let copy = SaveMerge.conflictCopy(of: file, device: device)
                try ours.write(to: copy, options: .atomic)
                copies.append(String(copy.path.dropFirst(root.path.count + 1)))
            }
        }
        try await run(["add", "-A"], in: root)
        try await run(["commit", "-q", "--no-edit", "--no-verify"], in: root)
        return copies
    }

    static func commitMessage(nameStatus: String) -> String {
        // "M\0path\0A\0path\0R100\0old\0new\0…"
        let fields = nameStatus.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        var entries: [(status: String, path: String)] = []
        var index = 0
        while index + 1 < fields.count {
            let status = fields[index]
            guard !status.isEmpty else { break }
            if status.hasPrefix("R") || status.hasPrefix("C"), index + 2 < fields.count {
                entries.append((status, fields[index + 2]))
                index += 3
            } else {
                entries.append((status, fields[index + 1]))
                index += 2
            }
        }
        if entries.count == 1, let entry = entries.first {
            let verb = switch entry.status.first {
            case "A": "Add"
            case "D": "Delete"
            case "R": "Rename"
            default: "Update"
            }
            return "\(verb) \((entry.path as NSString).lastPathComponent) from \(device)"
        }
        return "Update \(entries.count) files from \(device)"
    }

    // MARK: git

    @discardableResult
    private static func run(_ arguments: [String], in root: URL) async throws -> Data {
        // Automatic commits and rebases must also work when the configured signer needs approval.
        try await Git.run(["-c", "commit.gpgSign=false"] + arguments, in: root)
    }

    private static func text(_ arguments: [String], in root: URL) async throws -> String {
        String(decoding: try await Git.run(arguments, in: root), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Fetch and push: never ask for a password or passphrase (there's no one to answer).
    private static func network(_ arguments: [String], in root: URL) async throws {
        _ = try await Git.run(
            ["-c", "http.lowSpeedLimit=1", "-c", "http.lowSpeedTime=15"] + arguments, in: root,
            environment: ["GIT_SSH_COMMAND": "ssh -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=5 -o ServerAliveCountMax=2"]
        )
    }
}
