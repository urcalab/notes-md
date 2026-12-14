import Foundation

/// What an editor should write when the file changed on disk (a sync, another app) after it
/// last read or wrote it.
public enum SaveMerge: Equatable, Sendable {
    /// The disk didn't change, or both versions merge: write this and show it.
    case write(String)
    /// Both changed the same lines: write the editor's text, and keep the disk's in a copy.
    case conflict(ours: String, theirs: String)

    /// `base` is the text the editor last read or wrote; `ours` is what it has now; `disk` is
    /// what the file holds (nil if it can't be read, which leaves the editor's text).
    public static func resolve(base: String, ours: String, disk: String?) -> SaveMerge {
        guard let disk, disk != base else { return .write(ours) }
        if let merged = Merge3.merge(base: base, ours: ours, theirs: disk) { return .write(merged) }
        return .conflict(ours: ours, theirs: disk)
    }

    /// Where to keep a conflicting version: "ideas (Mac conflict).md", numbered if taken.
    public static func conflictCopy(of file: URL, device: String) -> URL {
        let folder = file.deletingLastPathComponent()
        let base = file.deletingPathExtension().lastPathComponent
        let fileExtension = file.pathExtension
        var number = 1
        while true {
            let suffix = number == 1 ? " (\(device) conflict)" : " (\(device) conflict \(number))"
            let candidate = folder.appendingPathComponent(base + suffix + (fileExtension.isEmpty ? "" : ".\(fileExtension)"))
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            number += 1
        }
    }
}
