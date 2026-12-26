import Foundation

/// A single spelling or grammar issue found in a note by the local checker.
public struct WritingIssue: Equatable, Hashable, Sendable {
    public enum Kind: String, Equatable, Hashable, Sendable, Codable {
        case spelling
        case grammar
    }

    public struct Suggestion: Equatable, Hashable, Sendable, Codable {
        public let replacement: String
        public let label: String

        public init(replacement: String, label: String) {
            self.replacement = replacement
            self.label = label
        }
    }

    /// Character range in UTF-16 code units (`NSString` / `NSTextStorage` coordinates).
    public let range: NSRange
    public let kind: Kind
    public let message: String
    public let original: String
    public let suggestions: [Suggestion]

    public init(
        range: NSRange,
        kind: Kind,
        message: String,
        original: String,
        suggestions: [Suggestion]
    ) {
        self.range = range
        self.kind = kind
        self.message = message
        self.original = original
        self.suggestions = suggestions
    }
}
