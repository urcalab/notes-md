import AppKit
import NotesMDCore

/// Discarding a file's changes since the last commit, with a way back: whatever is thrown away
/// goes to the Trash first.
enum DiscardChanges {
    /// Whether a change can be discarded from the Changes list. Conflicts are left to Git.
    static func isAvailable(for change: GitChange) -> Bool {
        change != .conflicted
    }

    /// The confirmation to show before discarding.
    static func confirmation(for url: URL, change: GitChange, isFolder: Bool) -> (message: String, detail: String, button: String) {
        let name = url.lastPathComponent
        switch change {
        case .untracked, .added:
            return (
                "Move “\(name)” to the Trash?",
                "\(isFolder ? "This folder isn’t" : "It isn’t") in the last commit, so discarding its changes removes it. You can get it back from the Trash.",
                "Move to Trash"
            )
        case .deleted:
            return ("Restore “\(name)”?", "It comes back as it was in the last commit.", "Restore")
        case .modified, .renamed, .conflicted:
            return (
                "Discard changes to “\(name)”?",
                "It goes back to how it was in the last commit. A copy of your version goes to the Trash.",
                "Discard Changes"
            )
        }
    }

    /// Discards the changes to `url`. `original` is the path a renamed file had in the last commit.
    static func perform(_ url: URL, change: GitChange, original: URL?, in repository: GitRepository) async throws {
        let fileManager = FileManager.default
        switch change {
        case .untracked:
            try fileManager.trashItem(at: url, resultingItemURL: nil)
        case .added:
            try await repository.unstageNewFiles([url])
            if fileManager.fileExists(atPath: url.path) { try fileManager.trashItem(at: url, resultingItemURL: nil) }
        case .modified, .renamed:
            if fileManager.fileExists(atPath: url.path) { try trashCopy(of: url) }
            try await repository.restoreFromLastCommit([url] + (original.map { [$0] } ?? []))
        case .deleted:
            try await repository.restoreFromLastCommit([url])
        case .conflicted:
            throw AppError("resolve the conflict with Git first")
        }
    }

    /// Puts a copy of `file` in the Trash, named so it's easy to find: "notes (discarded).md".
    static func trashCopy(of file: URL) throws {
        let fileManager = FileManager.default
        let scratch = try fileManager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: file, create: true)
        defer { try? fileManager.removeItem(at: scratch) }
        let base = file.deletingPathExtension().lastPathComponent
        let fileExtension = file.pathExtension
        let name = "\(base) (discarded)" + (fileExtension.isEmpty ? "" : ".\(fileExtension)")
        let copy = scratch.appendingPathComponent(name)
        try fileManager.copyItem(at: file, to: copy)
        try fileManager.trashItem(at: copy, resultingItemURL: nil)
    }
}
