import CryptoKit
import Foundation

/// Git's name for a file's contents: the hash of "blob <size>\0" followed by the bytes. It's
/// what GitHub's trees list, so comparing it with a local file's tells whether the file changed
/// without downloading anything.
public enum GitBlob {
    /// The hash a repository names its objects with, chosen when it was created. Comparing names
    /// made with the wrong one would make every file look changed.
    public enum Format: Sendable {
        case sha1, sha256

        /// The format of a repository, from the name of any of its objects.
        public init(sha: String) {
            self = sha.count == 64 ? .sha256 : .sha1
        }
    }

    public static func sha(of data: Data, format: Format = .sha1) -> String {
        switch format {
        case .sha1: name(of: data, using: Insecure.SHA1())
        case .sha256: name(of: data, using: SHA256())
        }
    }

    private static func name(of data: Data, using function: some HashFunction) -> String {
        var hash = function
        hash.update(data: Data("blob \(data.count)\0".utf8))
        hash.update(data: data)
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// Three-way merge of text, line by line, like `git merge` does for each file.
public enum Merge3 {
    /// `ours` and `theirs` both started from `base`. Returns the text with both sets of changes,
    /// or nil when they change the same lines (or lines right next to each other) differently.
    public static func merge(base: String, ours: String, theirs: String) -> String? {
        if ours == theirs { return ours }
        if ours == base { return theirs }
        if theirs == base { return ours }
        let baseLines = LineDiff.lines(of: base)
        let ourHunks = hunks(from: baseLines, to: LineDiff.lines(of: ours))
        let theirHunks = hunks(from: baseLines, to: LineDiff.lines(of: theirs))

        var result: [Substring] = []
        var position = 0
        var i = 0, j = 0
        while i < ourHunks.count || j < theirHunks.count {
            // The next group: hunks from either side that overlap or touch.
            var start = Int.max, end = 0
            var ours: [Hunk] = [], theirs: [Hunk] = []
            func takesNext(_ hunk: Hunk) -> Bool {
                ours.isEmpty && theirs.isEmpty || hunk.base.lowerBound <= end
            }
            while true {
                let nextOurs = i < ourHunks.count ? ourHunks[i] : nil
                let nextTheirs = j < theirHunks.count ? theirHunks[j] : nil
                let pickOurs: Bool
                switch (nextOurs, nextTheirs) {
                case (nil, nil): pickOurs = false
                case (.some, nil): pickOurs = true
                case (nil, .some): pickOurs = false
                case (.some(let a), .some(let b)): pickOurs = a.base.lowerBound <= b.base.lowerBound
                }
                guard let hunk = pickOurs ? nextOurs : nextTheirs, takesNext(hunk) else { break }
                start = min(start, hunk.base.lowerBound)
                end = max(end, hunk.base.upperBound)
                if pickOurs { ours.append(hunk); i += 1 } else { theirs.append(hunk); j += 1 }
            }
            result += baseLines[position..<start]
            let region = start..<end
            if theirs.isEmpty {
                result += apply(ours, to: baseLines, in: region)
            } else if ours.isEmpty {
                result += apply(theirs, to: baseLines, in: region)
            } else {
                let mine = apply(ours, to: baseLines, in: region)
                guard mine == apply(theirs, to: baseLines, in: region) else { return nil }
                result += mine
            }
            position = end
        }
        result += baseLines[position...]
        return result.joined(separator: "\n")
    }

    /// A run of base lines replaced by other lines (an insertion when `base` is empty).
    struct Hunk: Equatable {
        var base: Range<Int>
        var lines: [Substring]
    }

    static func hunks(from base: [Substring], to other: [Substring]) -> [Hunk] {
        var hunks: [Hunk] = []
        var current: Hunk?
        var position = 0
        func close() {
            if let hunk = current { hunks.append(hunk) }
            current = nil
        }
        for operation in LineDiff.script(old: base, new: other) {
            switch operation {
            case .equal(let o, _):
                close()
                position = o + 1
            case .removed(let o):
                let start = current?.base.lowerBound ?? o
                if current == nil { current = Hunk(base: o..<o, lines: []) }
                current?.base = start..<(o + 1)
                position = o + 1
            case .inserted(let n):
                if current == nil { current = Hunk(base: position..<position, lines: []) }
                current?.lines.append(other[n])
            }
        }
        close()
        return hunks
    }

    /// The lines of `region` once `hunks` (which all fall inside it) are applied.
    private static func apply(_ hunks: [Hunk], to base: [Substring], in region: Range<Int>) -> [Substring] {
        var lines: [Substring] = []
        var position = region.lowerBound
        for hunk in hunks {
            lines += base[position..<hunk.base.lowerBound]
            lines += hunk.lines
            position = hunk.base.upperBound
        }
        lines += base[position..<region.upperBound]
        return lines
    }
}
