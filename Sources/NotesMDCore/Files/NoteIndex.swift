import Foundation

/// A note as a list shows it, like Notes does: its first line as the title, the next one as a
/// preview, and when it last changed.
public struct NoteSummary: Identifiable, Hashable, Sendable {
    public var url: URL
    public var title: String
    public var preview: String
    public var modified: Date

    public var id: URL { url }
}

/// A folder's notes and subfolders, read from disk.
public enum NoteIndex {
    public static let noteExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "txt"]

    public static func isNote(_ url: URL) -> Bool {
        noteExtensions.contains(url.pathExtension.lowercased())
    }

    /// Subfolders (by name) and notes (newest first) directly in `folder`. Hidden files and
    /// folders, and folders that hold no notes at any depth (like an assets folder), are left out.
    public static func contents(of folder: URL) -> (folders: [URL], notes: [NoteSummary]) {
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey], options: [.skipsHiddenFiles]
        )) ?? []
        var folders: [URL] = []
        var notes: [NoteSummary] = []
        for url in urls {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
            if values?.isDirectory == true {
                if containsNotes(url) { folders.append(url) }
            } else if isNote(url), let summary = summary(of: url, modified: values?.contentModificationDate) {
                notes.append(summary)
            }
        }
        folders.sort { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        notes.sort { $0.modified != $1.modified ? $0.modified > $1.modified : $0.title < $1.title }
        return (folders, notes)
    }

    /// How many notes `folder` holds, counting subfolders.
    public static func noteCount(in folder: URL) -> Int {
        allNotes(in: folder).count
    }

    /// Every note under `folder`.
    public static func allNotes(in folder: URL) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        return enumerator.compactMap { $0 as? URL }.filter(isNote)
    }

    private static func containsNotes(_ folder: URL) -> Bool {
        guard let enumerator = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return false }
        return enumerator.contains { ($0 as? URL).map(isNote) ?? false }
    }

    public static func summary(of url: URL, modified: Date? = nil) -> NoteSummary? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        // The first few lines are enough for a title and a preview.
        let head = String(decoding: data.prefix(4096), as: UTF8.self)
        let (title, preview) = titleAndPreview(of: head)
        let date = modified ?? ((try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate) ?? .distantPast
        return NoteSummary(url: url, title: title.isEmpty ? url.deletingPathExtension().lastPathComponent : title, preview: preview, modified: date)
    }

    /// The first two lines with text, without their Markdown. Front matter is skipped.
    public static func titleAndPreview(of text: String) -> (title: String, preview: String) {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.first?.trimmingCharacters(in: .whitespaces) == "---",
           let end = lines.dropFirst().firstIndex(where: { ["---", "..."].contains($0.trimmingCharacters(in: .whitespaces)) }) {
            lines.removeSubrange(0...end)
        }
        let visible = lines.lazy.map(plain).filter { !$0.isEmpty }
        var iterator = visible.makeIterator()
        return (iterator.next() ?? "", iterator.next() ?? "")
    }

    /// A line as it reads, without heading, list, quote or emphasis markers.
    public static func plain(_ line: String) -> String {
        var text = line.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("```") || text.hasPrefix("~~~") || text.allSatisfy({ "-*_=".contains($0) }) { return "" }
        for pattern in [#"^#{1,6}\s+"#, #"^(>\s?)+"#, #"^([-*+]|\d+[.)])\s+(\[[ xX]\]\s+)?"#] {
            text = text.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        text = text.replacingOccurrences(of: #"!?\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(\*\*|__|~~|`)"#, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?<![\w*])[*_](?=\S)(.+?)(?<=\S)[*_](?![\w*])"#, with: "$1", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespaces)
    }

    /// A file name for a note titled `title`, unique in `folder`: "Ideas para el viaje.md".
    public static func fileName(forTitle title: String, in folder: URL, keeping current: URL? = nil) -> URL {
        var name = plain(title)
            .replacingOccurrences(of: #"[/\\:*?"<>|#\x00-\x1F]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        if name.count > 60 {
            name = String(name.prefix(60))
            if let space = name.lastIndex(of: " "), name.distance(from: name.startIndex, to: space) > 30 { name = String(name[..<space]) }
        }
        if name.isEmpty { name = "Untitled" }
        var candidate = folder.appendingPathComponent(name + ".md")
        var number = 2
        while FileManager.default.fileExists(atPath: candidate.path), candidate.standardizedFileURL != current?.standardizedFileURL {
            candidate = folder.appendingPathComponent("\(name) \(number).md")
            number += 1
        }
        return candidate
    }

    /// Notes under `folder` whose text contains `query`, ignoring case and accents.
    public static func search(_ query: String, in folder: URL) -> [NoteSummary] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        return allNotes(in: folder).compactMap { url -> NoteSummary? in
            guard let text = try? String(contentsOf: url, encoding: .utf8),
                  words.allSatisfy({ text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil })
            else { return nil }
            return summary(of: url)
        }
        .sorted { $0.modified > $1.modified }
    }
}
