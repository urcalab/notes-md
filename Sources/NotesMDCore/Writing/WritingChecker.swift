import Foundation
import HarperCore
import NaturalLanguage

/// Offline English spelling and grammar checker backed by Harper (`harper-core`), with automatic
/// English detection via Apple's `NaturalLanguage` framework so non-English notes (e.g. Spanish)
/// stay quiet.
public enum WritingChecker {
    private struct RawIssue: Decodable {
        let location: Int
        let length: Int
        let kind: WritingIssue.Kind
        let message: String
        let original: String
        let suggestions: [WritingIssue.Suggestion]
    }

    /// Collects character ranges in `text` that should never receive spelling/grammar underlines
    /// (code blocks, front matter, inline code, images, hidden Markdown syntax, and bare URLs).
    public static func excludedRanges(in text: NSAttributedString) -> [NSRange] {
        let whole = NSRange(location: 0, length: text.length)
        guard whole.length > 0 else { return [] }
        let string = text.string as NSString
        var ranges: [NSRange] = []

        text.enumerateAttributes(in: whole, options: []) { attributes, range, _ in
            if attributes[.mdCodeBlock] != nil
                || attributes[.mdInlineCode] != nil
                || attributes[.mdImage] != nil
                || attributes[.mdHidden] != nil
                || attributes[.mdRule] != nil
                || attributes[.mdTask] != nil
                || attributes[.mdBullet] != nil
            {
                ranges.append(range)
                return
            }
            if let link = attributes[.mdLink] as? String {
                let visible = string.substring(with: range)
                if visible == link || visible.hasPrefix("http://") || visible.hasPrefix("https://") || visible.hasPrefix("mailto:") {
                    ranges.append(range)
                }
            }
        }
        return mergeSortedRanges(ranges)
    }

    /// Runs Harper locally over `text` and returns English spelling & grammar issues in UTF-16
    /// `NSRange` coordinates. Safe to call from a background thread.
    public static func check(
        _ text: String,
        fileKind: FileKind = .markdown,
        ignoredWords: Set<String> = WritingSettings.ignoredWords,
        excludedRanges: [NSRange] = []
    ) -> [WritingIssue] {
        guard fileKind != .code, !text.isEmpty else { return [] }
        let nsText = text as NSString
        guard nsText.length > 0 else { return [] }

        let rawIssues = runHarper(
            text: text,
            ignoredWords: ignoredWords,
            isMarkdown: fileKind == .markdown
        )
        guard !rawIssues.isEmpty else { return [] }

        let excluded = mergeSortedRanges(excludedRanges)
        let languageFilter = EnglishLanguageFilter(text: nsText, excludedRanges: excluded)

        var results: [WritingIssue] = []
        results.reserveCapacity(rawIssues.count)

        for raw in rawIssues {
            let range = NSRange(location: raw.location, length: raw.length)
            guard range.location >= 0, range.length > 0, NSMaxRange(range) <= nsText.length else { continue }
            guard !overlaps(range, excluded) else { continue }
            guard languageFilter.shouldCheck(range: range) else { continue }
            results.append(WritingIssue(
                range: range,
                kind: raw.kind,
                message: raw.message,
                original: raw.original,
                suggestions: raw.suggestions
            ))
        }
        return results
    }

    private static func runHarper(
        text: String,
        ignoredWords: Set<String>,
        isMarkdown: Bool
    ) -> [RawIssue] {
        let ignored = ignoredWords.sorted().joined(separator: "\n")
        let jsonPointer: UnsafeMutablePointer<CChar>? = text.withCString { textPtr in
            ignored.withCString { ignoredPtr in
                harper_lint(textPtr, ignoredPtr, isMarkdown ? 1 : 0)
            }
        }
        guard let jsonPointer else { return [] }
        defer { harper_string_free(jsonPointer) }
        let data = Data(bytes: jsonPointer, count: strlen(jsonPointer))
        return (try? JSONDecoder().decode([RawIssue].self, from: data)) ?? []
    }

    private static func mergeSortedRanges(_ ranges: [NSRange]) -> [NSRange] {
        guard ranges.count > 1 else { return ranges }
        let sorted = ranges.sorted { lhs, rhs in
            lhs.location != rhs.location ? lhs.location < rhs.location : lhs.length < rhs.length
        }
        var merged: [NSRange] = []
        merged.reserveCapacity(sorted.count)
        for range in sorted where range.length > 0 {
            if let last = merged.last, NSMaxRange(last) >= range.location {
                let end = max(NSMaxRange(last), NSMaxRange(range))
                merged[merged.count - 1] = NSRange(location: last.location, length: end - last.location)
            } else {
                merged.append(range)
            }
        }
        return merged
    }

    private static func overlaps(_ range: NSRange, _ sortedExcluded: [NSRange]) -> Bool {
        guard !sortedExcluded.isEmpty else { return false }
        let start = range.location
        let end = NSMaxRange(range)
        var low = 0
        var high = sortedExcluded.count - 1
        while low <= high {
            let mid = (low + high) / 2
            let candidate = sortedExcluded[mid]
            let candidateEnd = NSMaxRange(candidate)
            if candidateEnd <= start {
                low = mid + 1
            } else if candidate.location >= end {
                high = mid - 1
            } else {
                return true
            }
        }
        return false
    }
}

/// Decides whether a paragraph is English (or ambiguous/short in an English document), so notes
/// or paragraphs clearly written in another language (e.g. Spanish) aren't flagged by Harper.
private final class EnglishLanguageFilter {
    private let text: NSString
    private let excludedRanges: [NSRange]
    private var paragraphDecisions: [Int: Bool] = [:]
    private lazy var documentIsNonEnglish: Bool = {
        let prose = visibleProse(in: NSRange(location: 0, length: text.length))
        guard wordCount(in: prose) >= 6 else { return false }
        return isConfidentlyNonEnglish(prose, minTopConfidence: 0.65, maxEnglishConfidence: 0.25)
    }()

    init(text: NSString, excludedRanges: [NSRange]) {
        self.text = text
        self.excludedRanges = excludedRanges
    }

    func shouldCheck(range: NSRange) -> Bool {
        let paragraph = text.paragraphRange(for: range)
        if let cached = paragraphDecisions[paragraph.location] {
            return cached
        }
        let prose = visibleProse(in: paragraph)
        let words = wordCount(in: prose)
        let decision: Bool
        if words >= 4 {
            decision = !isConfidentlyNonEnglish(prose, minTopConfidence: 0.60, maxEnglishConfidence: 0.30)
        } else {
            decision = !documentIsNonEnglish
        }
        paragraphDecisions[paragraph.location] = decision
        return decision
    }

    private func visibleProse(in range: NSRange) -> String {
        guard range.length > 0 else { return "" }
        if excludedRanges.isEmpty {
            return text.substring(with: range)
        }
        var result = ""
        var cursor = range.location
        let end = NSMaxRange(range)
        for excluded in excludedRanges {
            let exEnd = NSMaxRange(excluded)
            if exEnd <= cursor { continue }
            if excluded.location >= end { break }
            if excluded.location > cursor {
                result += text.substring(with: NSRange(location: cursor, length: excluded.location - cursor))
            }
            result += " "
            cursor = min(exEnd, end)
        }
        if cursor < end {
            result += text.substring(with: NSRange(location: cursor, length: end - cursor))
        }
        return result
    }

    private func wordCount(in prose: String) -> Int {
        var count = 0
        let ns = prose as NSString
        ns.enumerateSubstrings(in: NSRange(location: 0, length: ns.length), options: [.byWords, .substringNotRequired]) { _, _, _, _ in
            count += 1
        }
        return count
    }

    private func isConfidentlyNonEnglish(
        _ prose: String,
        minTopConfidence: Double,
        maxEnglishConfidence: Double
    ) -> Bool {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(prose)
        let hypotheses = recognizer.languageHypotheses(withMaximum: 3)
        guard let top = hypotheses.max(by: { $0.value < $1.value }) else { return false }
        if top.key == .english { return false }
        let englishScore = hypotheses[.english] ?? 0
        return top.value >= minTopConfidence && englishScore < maxEnglishConfidence
    }
}
