import Foundation

/// Text edits that keep lists and quotes going while typing: Return continues them, and Tab and
/// Shift-Tab nest list items. Pure functions over the text, so they can be tested without a view.
public enum ListEditing {
    public struct Edit: Equatable {
        public var range: NSRange
        public var text: String

        public init(range: NSRange, text: String) {
            self.range = range
            self.text = text
        }
    }

    static let item = try! NSRegularExpression(pattern: #"^([ \t]*)(?:([-*+])|(\d{1,9})([.)]))([ \t]+)(\[[ xX]\](?:[ \t]+|$))?"#)
    static let quote = try! NSRegularExpression(pattern: #"^(?:[ \t]*>[ \t]?)+"#)

    /// The edit Return should make on a list or quote line, or nil for a plain newline.
    /// On an empty item it removes the marker, which ends the list.
    public static func newline(in text: NSString, selection: NSRange) -> Edit? {
        guard selection.length == 0 else { return nil }
        let content = lineContent(in: text, at: selection.location)
        let line = text.substring(with: content) as NSString
        let cursor = selection.location - content.location
        let whole = NSRange(location: 0, length: line.length)

        if let match = item.firstMatch(in: line as String, range: whole) {
            guard cursor >= match.range.length else { return nil }
            if match.range.length == line.length {
                return Edit(range: content, text: "")
            }
            let indent = line.substring(with: match.range(at: 1))
            let marker: String
            if match.range(at: 2).location != NSNotFound {
                marker = line.substring(with: match.range(at: 2))
            } else {
                let number = (Int(line.substring(with: match.range(at: 3))) ?? 0) + 1
                marker = "\(number)" + line.substring(with: match.range(at: 4))
            }
            let spacing = line.substring(with: match.range(at: 5))
            let task = match.range(at: 6).location != NSNotFound ? "[ ] " : ""
            return Edit(range: selection, text: "\n" + indent + marker + spacing + task)
        }

        if let match = quote.firstMatch(in: line as String, range: whole) {
            guard cursor >= match.range.length else { return nil }
            if match.range.length == line.length {
                return Edit(range: content, text: "")
            }
            return Edit(range: selection, text: "\n" + line.substring(with: match.range))
        }
        return nil
    }

    /// Edits that indent (or outdent) every line of the selection by one tab, if they are all
    /// list items. Nil otherwise, so Tab inserts a tab as usual. Edits are in ascending order.
    public static func indent(in text: NSString, selection: NSRange, outdent: Bool) -> [Edit]? {
        var edits: [Edit] = []
        var location = text.lineRange(for: NSRange(location: selection.location, length: 0)).location
        let end = max(NSMaxRange(selection), location)
        repeat {
            let content = lineContent(in: text, at: location)
            let line = text.substring(with: content)
            guard item.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) != nil else {
                return nil
            }
            if outdent {
                let removable = leadingIndentUnit(line)
                if removable > 0 {
                    edits.append(Edit(range: NSRange(location: content.location, length: removable), text: ""))
                }
            } else {
                edits.append(Edit(range: NSRange(location: content.location, length: 0), text: "\t"))
            }
            location = NSMaxRange(text.lineRange(for: NSRange(location: content.location, length: 0)))
        } while location < end && location < text.length
        return edits
    }

    /// Where a location ends up after `edits` (ascending, in the original text's coordinates).
    public static func map(_ location: Int, through edits: [Edit]) -> Int {
        var delta = 0
        for edit in edits {
            if location < edit.range.location { break }
            let inserted = (edit.text as NSString).length
            if location >= NSMaxRange(edit.range) {
                delta += inserted - edit.range.length
            } else {
                return edit.range.location + delta + min(location - edit.range.location, inserted)
            }
        }
        return location + delta
    }

    private static func lineContent(in text: NSString, at location: Int) -> NSRange {
        var start = 0, contentsEnd = 0
        text.getLineStart(&start, end: nil, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
        return NSRange(location: start, length: contentsEnd - start)
    }

    /// Length of one level of indentation at the start of the line: a tab, or up to 4 spaces.
    private static func leadingIndentUnit(_ line: String) -> Int {
        if line.hasPrefix("\t") { return 1 }
        return line.prefix(4).prefix { $0 == " " }.count
    }
}
