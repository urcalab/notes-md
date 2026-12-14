import Foundation

/// Line-by-line comparison of a file with its last committed version.
public enum LineDiff {
    /// A run of changed lines, in the coordinates of the current text, for the editor's margin.
    public struct Marker: Equatable, Sendable {
        public enum Kind: Sendable { case added, modified, deleted }
        /// Lines of the current text. Empty for `deleted`: lines were removed before `lines.lowerBound`.
        public var lines: Range<Int>
        public var kind: Kind

        public init(lines: Range<Int>, kind: Kind) {
            self.lines = lines
            self.kind = kind
        }
    }

    /// Margin markers plus where each line of the current text starts, to place them.
    public struct Markers: Equatable, Sendable {
        public var markers: [Marker] = []
        /// UTF-16 offset of every line of the current text.
        public var lineStarts: [Int] = [0]

        public init(markers: [Marker] = [], lineStarts: [Int] = [0]) {
            self.markers = markers
            self.lineStarts = lineStarts
        }

        public func offset(ofLine line: Int, length: Int) -> Int {
            line < lineStarts.count ? min(lineStarts[line], length) : length
        }
    }

    public struct Line: Equatable, Sendable {
        public enum Kind: Sendable { case context, added, removed }
        public var kind: Kind
        public var text: String
        public var oldNumber: Int?
        public var newNumber: Int?
    }

    /// Changed lines with a few unchanged lines around them.
    public struct Hunk: Equatable, Sendable {
        public var lines: [Line]
    }

    /// Files longer than this (old plus new lines) aren't compared, to keep typing fast.
    public static let maxLines = 40_000

    // MARK: Margin markers

    /// Markers for `new` against `old`. A nil `old` means the file is new: every line is added.
    public static func markers(old: String?, new: String) -> Markers {
        let newLines = lines(of: new)
        var result = Markers(lineStarts: lineStarts(of: new))
        guard let old else {
            if !new.isEmpty { result.markers = [Marker(lines: 0..<newLines.count, kind: .added)] }
            return result
        }
        let oldLines = lines(of: old)
        guard oldLines.count + newLines.count <= maxLines else { return result }

        var removed = 0
        var insertedStart: Int?
        var insertedEnd = 0
        func flush(at newIndex: Int) {
            if let start = insertedStart {
                result.markers.append(Marker(lines: start..<insertedEnd, kind: removed > 0 ? .modified : .added))
            } else if removed > 0 {
                result.markers.append(Marker(lines: newIndex..<newIndex, kind: .deleted))
            }
            removed = 0
            insertedStart = nil
        }
        for operation in script(old: oldLines, new: newLines) {
            switch operation {
            case .removed:
                removed += 1
            case .inserted(let index):
                if insertedStart == nil { insertedStart = index }
                insertedEnd = index + 1
            case .equal(_, let index):
                flush(at: index)
            }
        }
        flush(at: newLines.count)
        return result
    }

    // MARK: Hunks

    /// The changes between `old` and `new`, with `context` unchanged lines around each.
    /// A nil `old` means the file is new; an empty `new` with an `old` means it was deleted.
    public static func hunks(old: String?, new: String, context: Int = 3) -> [Hunk] {
        let oldLines = old.map(lines(of:)) ?? []
        let newLines = new.isEmpty ? [] : lines(of: new)
        guard oldLines.count + newLines.count <= maxLines else { return [] }
        let all: [Line] = script(old: oldLines, new: newLines).map { operation in
            switch operation {
            case .equal(let o, let n):
                Line(kind: .context, text: String(newLines[n]), oldNumber: o + 1, newNumber: n + 1)
            case .removed(let o):
                Line(kind: .removed, text: String(oldLines[o]), oldNumber: o + 1, newNumber: nil)
            case .inserted(let n):
                Line(kind: .added, text: String(newLines[n]), oldNumber: nil, newNumber: n + 1)
            }
        }
        var ranges: [Range<Int>] = []
        for (index, line) in all.enumerated() where line.kind != .context {
            let range = max(0, index - context)..<min(all.count, index + context + 1)
            if let last = ranges.last, range.lowerBound <= last.upperBound {
                ranges[ranges.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                ranges.append(range)
            }
        }
        return ranges.map { Hunk(lines: Array(all[$0])) }
    }

    // MARK: Edit script

    public enum Operation: Equatable, Sendable {
        case equal(Int, Int)
        case removed(Int)
        case inserted(Int)
    }

    /// The lines kept, removed and inserted to turn `old` into `new`, in order.
    public static func script(old: [Substring], new: [Substring]) -> [Operation] {
        var removed = Set<Int>()
        var inserted = Set<Int>()
        for change in new.difference(from: old) {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var operations: [Operation] = []
        operations.reserveCapacity(max(old.count, new.count))
        var o = 0, n = 0
        while o < old.count || n < new.count {
            if o < old.count, removed.contains(o) || n >= new.count {
                operations.append(.removed(o))
                o += 1
            } else if n < new.count, inserted.contains(n) || o >= old.count {
                operations.append(.inserted(n))
                n += 1
            } else {
                operations.append(.equal(o, n))
                o += 1
                n += 1
            }
        }
        return operations
    }

    public static func lines(of text: String) -> [Substring] {
        text.split(separator: "\n", omittingEmptySubsequences: false)
    }

    public static func lineStarts(of text: String) -> [Int] {
        var starts = [0]
        var offset = 0
        for unit in text.utf16 {
            offset += 1
            if unit == 0x0A { starts.append(offset) }
        }
        return starts
    }
}
