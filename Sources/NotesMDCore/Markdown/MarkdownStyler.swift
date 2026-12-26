#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// What kind of file is open, which decides how it is styled.
public enum FileKind: Equatable, Sendable {
    case markdown, prose, code

    public init(_ url: URL) {
        switch url.pathExtension.lowercased() {
        case "md", "markdown", "mdown", "mkd", "mdx": self = .markdown
        case "txt", "text", "": self = .prose
        default: self = .code
        }
    }
}

/// Styles a text storage as live-preview Markdown while it is edited.
///
/// Every line gets fonts and colors from its own text, plus attributes that tell the layout
/// manager which syntax to hide and what to draw. Fenced code blocks and front matter depend on
/// earlier lines, so the styler keeps the kind of every line: an edit restyles the lines it
/// touched plus any later line whose kind changed (for example, after typing a ```).
///
/// As the text storage's delegate it only notes which characters changed. The styling happens
/// in `flush`, which the editor calls once each edit is complete. Styling during the edit would
/// make the edited range cover whole lines, and NSTextView then moves the insertion point to
/// the end of that range: typing in the middle of a document would jump to the next line.
#if canImport(AppKit)
public typealias TextStorageEditActions = NSTextStorageEditActions
#else
public typealias TextStorageEditActions = NSTextStorage.EditActions
#endif

public final class MarkdownStyler: NSObject, NSTextStorageDelegate {
    enum LineKind: Equatable { case text, openingFence, closingFence, code, frontMatter }

    public var fileKind: FileKind = .markdown
    /// Called on character edits so overlays (like spelling/grammar underlines) stay aligned.
    public var onCharactersEdited: ((NSRange, Int) -> Void)?
    private var kinds: [LineKind] = []
    /// Characters edited since the last `flush`, in current coordinates.
    private var pending: NSRange?

    /// Forget the previous document, so the next edit restyles everything.
    public func reset() {
        kinds = []
        pending = nil
    }

    public func textStorage(
        _ textStorage: NSTextStorage,
        willProcessEditing editedMask: TextStorageEditActions,
        range editedRange: NSRange,
        changeInLength delta: Int
    ) {
        guard editedMask.contains(.editedCharacters) else { return }
        pending = Self.merge(pending, with: editedRange, changeInLength: delta)
        onCharactersEdited?(editedRange, delta)
    }

    /// Styles the lines edited since the last call, as a change of attributes only (which
    /// leaves the selection alone).
    public func flush(_ storage: NSTextStorage) {
        guard let range = pending else { return }
        pending = nil
        let length = storage.length
        let location = min(range.location, length)
        storage.beginEditing()
        restyle(storage, editedRange: NSRange(location: location, length: min(range.length, length - location)))
        storage.endEditing()
    }

    /// Styles the whole text again, for example after the theme changed.
    public func restyleAll(_ storage: NSTextStorage) {
        kinds = []
        pending = NSRange(location: 0, length: storage.length)
        flush(storage)
    }

    /// `pending` (from before an edit) moved by the edit, joined with the edited range.
    static func merge(_ pending: NSRange?, with edited: NSRange, changeInLength delta: Int) -> NSRange {
        guard var old = pending else { return edited }
        let oldEditEnd = NSMaxRange(edited) - delta
        if old.location >= oldEditEnd {
            old.location += delta
        } else if NSMaxRange(old) > edited.location {
            old.length = max(0, old.length + delta)
        }
        return NSUnionRange(old, edited)
    }

    func restyle(_ storage: NSTextStorage, editedRange: NSRange) {
        let string = storage.string as NSString
        guard fileKind == .markdown else {
            let attributes = fileKind == .code ? Theme.plainCodeAttributes : Theme.bodyAttributes
            let range = string.paragraphRange(for: NSIntersectionRange(editedRange, NSRange(location: 0, length: string.length)))
            if range.length > 0 { storage.setAttributes(attributes, range: range) }
            return
        }

        let lines = Self.lineRanges(of: string)
        let newKinds = Self.classify(string, lines: lines)
        let first = Self.lineIndex(containing: editedRange.location, in: lines)
        var last = Self.lineIndex(containing: NSMaxRange(editedRange), in: lines)
        if kinds.isEmpty {
            last = lines.count - 1
        } else {
            // Lines after the edit map to old lines shifted by the change in line count.
            let shift = newKinds.count - kinds.count
            var index = lines.count - 1
            while index > last {
                let old = index - shift
                if old < 0 || old >= kinds.count || kinds[old] != newKinds[index] {
                    last = index
                    break
                }
                index -= 1
            }
        }
        kinds = newKinds
        for index in first...last {
            styleLine(storage, string, lines[index], newKinds[index])
        }
    }

    // MARK: Lines

    static func lineRanges(of string: NSString) -> [NSRange] {
        var lines: [NSRange] = []
        var start = 0
        while start < string.length {
            var end = 0
            string.getParagraphStart(nil, end: &end, contentsEnd: nil, for: NSRange(location: start, length: 0))
            lines.append(NSRange(location: start, length: end - start))
            start = end
        }
        if lines.isEmpty || isParagraphSeparator(string.character(at: string.length - 1)) {
            lines.append(NSRange(location: string.length, length: 0))
        }
        return lines
    }

    static func lineIndex(containing location: Int, in lines: [NSRange]) -> Int {
        var low = 0, high = lines.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lines[mid].location <= location { low = mid } else { high = mid - 1 }
        }
        return low
    }

    static func classify(_ string: NSString, lines: [NSRange]) -> [LineKind] {
        var kinds = [LineKind](repeating: .text, count: lines.count)
        var index = 0

        // Front matter: a `---` first line, closed by `---` or `...`.
        if lines.count > 1, isLine(string, lines[0], oneOf: ["---"]) {
            var close = 1
            while close < lines.count, !isLine(string, lines[close], oneOf: ["---", "..."]) { close += 1 }
            if close < lines.count {
                for line in 0...close { kinds[line] = .frontMatter }
                index = close + 1
            }
        }

        var open: (char: unichar, count: Int)?
        while index < lines.count {
            if let fence = fenceMarker(string, lines[index]) {
                if let current = open {
                    if fence.char == current.char, fence.count >= current.count, fence.isBare {
                        kinds[index] = .closingFence
                        open = nil
                    } else {
                        kinds[index] = .code
                    }
                } else {
                    kinds[index] = .openingFence
                    open = (fence.char, fence.count)
                }
            } else {
                kinds[index] = open == nil ? .text : .code
            }
            index += 1
        }
        return kinds
    }

    /// The fence character and length if the line is a ``` or ~~~ fence.
    static func fenceMarker(_ string: NSString, _ line: NSRange) -> (char: unichar, count: Int, isBare: Bool)? {
        var index = line.location
        let end = NSMaxRange(line)
        while index < end, isBlank(string.character(at: index)) { index += 1 }
        guard index < end else { return nil }
        let char = string.character(at: index)
        guard char == 0x60 || char == 0x7E else { return nil }  // ` or ~
        var count = 0
        while index < end, string.character(at: index) == char {
            index += 1
            count += 1
        }
        guard count >= 3 else { return nil }
        var isBare = true
        while index < end {
            let rest = string.character(at: index)
            if !isBlank(rest), !isParagraphSeparator(rest) {
                isBare = false
                if char == 0x60, rest == 0x60 { return nil }  // a backtick fence's info can't hold backticks
            }
            index += 1
        }
        return (char, count, isBare)
    }

    private static func isLine(_ string: NSString, _ line: NSRange, oneOf values: [String]) -> Bool {
        guard line.length <= 8 else { return false }
        let text = string.substring(with: line).trimmingCharacters(in: .whitespacesAndNewlines)
        return values.contains(text)
    }

    private static func isBlank(_ char: unichar) -> Bool { char == 0x20 || char == 0x09 }

    private static func isParagraphSeparator(_ char: unichar) -> Bool {
        char == 0x0A || char == 0x0D || char == 0x2029
    }

    private static func contentRange(_ string: NSString, _ line: NSRange) -> NSRange {
        var end = NSMaxRange(line)
        while end > line.location, isParagraphSeparator(string.character(at: end - 1)) { end -= 1 }
        return NSRange(location: line.location, length: end - line.location)
    }

    // MARK: Block styling

    private func styleLine(_ storage: NSTextStorage, _ string: NSString, _ line: NSRange, _ kind: LineKind) {
        guard line.length > 0 else { return }
        switch kind {
        case .code:
            storage.setAttributes(Theme.codeBlockAttributes(color: Theme.text), range: line)
        case .openingFence:
            storage.setAttributes(Theme.codeBlockAttributes(color: Theme.syntax, edge: .top), range: line)
        case .closingFence:
            storage.setAttributes(Theme.codeBlockAttributes(color: Theme.syntax, edge: .bottom), range: line)
        case .frontMatter:
            storage.setAttributes(Theme.codeBlockAttributes(color: Theme.secondaryText), range: line)
        case .text:
            storage.setAttributes(Theme.bodyAttributes, range: line)
            styleTextLine(storage, string, line)
        }
    }

    private func styleTextLine(_ storage: NSTextStorage, _ string: NSString, _ line: NSRange) {
        let content = Self.contentRange(string, line)
        guard content.length > 0 else { return }
        let text = string.substring(with: content)
        let ns = text as NSString
        let whole = NSRange(location: 0, length: ns.length)
        let offset = content.location
        func absolute(_ range: NSRange) -> NSRange {
            NSRange(location: range.location + offset, length: range.length)
        }
        var inlineStart = 0

        if Self.rule.firstMatch(in: text, range: whole) != nil {
            storage.addAttributes([.mdRule: true, .mdHidden: true, .foregroundColor: Theme.syntax], range: content)
            return
        }

        if let match = Self.heading.firstMatch(in: text, range: whole) {
            let level = match.range(at: 1).length
            storage.addAttributes([
                .font: Theme.headingFont(level: level),
                .paragraphStyle: Theme.paragraph(spacingBefore: Theme.headingSpacing(level: level)),
            ], range: line)
            hide(storage, absolute(match.range))
            inlineStart = match.range.length
        } else if let match = Self.quote.firstMatch(in: text, range: whole) {
            storage.addAttributes([
                .mdQuote: true,
                .foregroundColor: Theme.secondaryText,
                .paragraphStyle: Theme.paragraph(headIndent: Theme.quoteIndent, firstLineHeadIndent: Theme.quoteIndent),
            ], range: line)
            hide(storage, absolute(match.range))
            inlineStart = match.range.length
        } else if let match = Self.listItem.firstMatch(in: text, range: whole) {
            let indent = match.range(at: 1)
            let marker = match.range(at: 2)
            let box = match.range(at: 4)
            let prefixEnd = NSMaxRange(match.range)
            let hanging: CGFloat
            if box.location != NSNotFound {
                let checked = ns.substring(with: box) != "[ ]"
                // A task shows only its checkbox: the "- " before it is syntax.
                hide(storage, absolute(NSRange(location: marker.location, length: box.location - marker.location)))
                storage.addAttributes([.mdTask: checked, .font: Theme.codeFont], range: absolute(box))
                if checked, prefixEnd < ns.length {
                    storage.addAttributes([
                        .foregroundColor: Theme.secondaryText,
                        .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                    ], range: absolute(NSRange(location: prefixEnd, length: ns.length - prefixEnd)))
                }
                hanging = Theme.width(of: ns.substring(with: indent))
                    + Theme.width(of: "[ ]", font: Theme.codeFont)
                    + Theme.width(of: ns.substring(with: NSRange(location: NSMaxRange(box), length: prefixEnd - NSMaxRange(box))))
            } else {
                if marker.length == 1 {
                    storage.addAttribute(.mdBullet, value: true, range: absolute(marker))
                }
                storage.addAttribute(.foregroundColor, value: Theme.secondaryText, range: absolute(marker))
                hanging = Theme.width(of: ns.substring(to: prefixEnd))
            }
            storage.addAttribute(.paragraphStyle, value: Theme.paragraph(headIndent: hanging), range: line)
            inlineStart = prefixEnd
        } else if ns.trimmingCharacters(in: .whitespaces).hasPrefix("|") {
            // Pipe tables stay as text, in a monospaced font so aligned columns line up.
            storage.addAttribute(.font, value: Theme.codeFont, range: content)
            for match in Self.pipe.matches(in: text, range: whole) {
                storage.addAttribute(.foregroundColor, value: Theme.syntax, range: absolute(match.range))
            }
        }

        styleInline(storage, text: ns, offset: offset, from: inlineStart)
    }

    // MARK: Inline styling

    private func styleInline(_ storage: NSTextStorage, text: NSString, offset: Int, from start: Int) {
        guard start < text.length else { return }
        let string = text as String
        let range = NSRange(location: start, length: text.length - start)
        var taken = IndexSet()
        func absolute(_ range: NSRange) -> NSRange {
            NSRange(location: range.location + offset, length: range.length)
        }
        func isFree(_ range: NSRange) -> Bool {
            range.length == 0 || !taken.intersects(integersIn: range.location..<NSMaxRange(range))
        }
        func take(_ range: NSRange) {
            if range.length > 0 { taken.insert(integersIn: range.location..<NSMaxRange(range)) }
        }

        for match in Self.inlineCode.matches(in: string, range: range) {
            let ticks = match.range(at: 1).length
            let inner = NSRange(location: match.range.location + ticks, length: match.range.length - 2 * ticks)
            let size = (storage.attribute(.font, at: absolute(inner).location, effectiveRange: nil) as? PlatformFont)?.pointSize ?? Theme.bodySize
            storage.addAttributes([.font: Theme.codeFont(size: size - 1.5), .mdInlineCode: true], range: absolute(inner))
            hide(storage, absolute(NSRange(location: match.range.location, length: ticks)))
            hide(storage, absolute(NSRange(location: NSMaxRange(inner), length: ticks)))
            take(match.range)
        }

        for match in Self.link.matches(in: string, range: range) where isFree(match.range) {
            let label = match.range(at: 2)
            let url = Self.linkTarget(text.substring(with: match.range(at: 3)))
            // An image alone on its line is shown as the image itself.
            if match.range(at: 1).length == 1, start == 0,
               string.trimmingCharacters(in: .whitespaces) == text.substring(with: match.range) {
                storage.addAttribute(.mdImage, value: url, range: absolute(match.range))
            }
            if label.length == 0 {
                storage.addAttributes([.foregroundColor: Theme.link, .mdLink: url], range: absolute(match.range))
                take(match.range)
                continue
            }
            let opening = NSRange(location: match.range.location, length: label.location - match.range.location)
            let closing = NSRange(location: NSMaxRange(label), length: NSMaxRange(match.range) - NSMaxRange(label))
            hide(storage, absolute(opening))
            hide(storage, absolute(closing))
            storage.addAttributes([.foregroundColor: Theme.link, .mdLink: url], range: absolute(label))
            take(opening)
            take(closing)
        }

        for match in Self.autolink.matches(in: string, range: range) where isFree(match.range) {
            let bracketed = match.range(at: 1).location != NSNotFound
            let url = bracketed ? match.range(at: 1) : match.range(at: 2)
            storage.addAttributes([.foregroundColor: Theme.link, .mdLink: text.substring(with: url)], range: absolute(url))
            if bracketed {
                hide(storage, absolute(NSRange(location: match.range.location, length: 1)))
                hide(storage, absolute(NSRange(location: NSMaxRange(match.range) - 1, length: 1)))
            }
            take(match.range)
        }

        let emphasis: [(NSRegularExpression, Int, (NSRange) -> Void)] = [
            (Self.boldItalic, 3, { self.addTraits(bold: true, italic: true, storage, absolute($0)) }),
            (Self.bold, 2, { self.addTraits(bold: true, italic: false, storage, absolute($0)) }),
            (Self.italicStar, 1, { self.addTraits(bold: false, italic: true, storage, absolute($0)) }),
            (Self.italicUnderscore, 1, { self.addTraits(bold: false, italic: true, storage, absolute($0)) }),
            (Self.strike, 2, { storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: absolute($0)) }),
        ]
        for (regex, markerLength, apply) in emphasis {
            for match in regex.matches(in: string, range: range) {
                let opening = NSRange(location: match.range.location, length: markerLength)
                let closing = NSRange(location: NSMaxRange(match.range) - markerLength, length: markerLength)
                guard isFree(opening), isFree(closing) else { continue }
                apply(NSRange(location: NSMaxRange(opening), length: closing.location - NSMaxRange(opening)))
                hide(storage, absolute(opening))
                hide(storage, absolute(closing))
                take(opening)
                take(closing)
            }
        }
    }

    /// The destination of a link: `<a b.png>` or the first word of `a.png "title"`.
    public static func linkTarget(_ raw: String) -> String {
        let target = raw.trimmingCharacters(in: .whitespaces)
        if target.hasPrefix("<"), let close = target.firstIndex(of: ">") {
            return String(target[target.index(after: target.startIndex)..<close])
        }
        return target.split(separator: " ").first.map(String.init) ?? target
    }

    private func hide(_ storage: NSTextStorage, _ range: NSRange) {
        guard range.length > 0 else { return }
        storage.addAttributes([.mdHidden: true, .foregroundColor: Theme.syntax], range: range)
    }

    private func addTraits(bold: Bool, italic: Bool, _ storage: NSTextStorage, _ range: NSRange) {
        guard range.length > 0 else { return }
        storage.enumerateAttribute(.font, in: range) { value, subrange, _ in
            guard let font = value as? PlatformFont else { return }
            storage.addAttribute(.font, value: font.adding(bold: bold, italic: italic), range: subrange)
        }
    }

    // MARK: Patterns

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // The patterns are constants; a typo should fail loudly in development.
        try! NSRegularExpression(pattern: pattern)
    }

    static let heading = regex(#"^ {0,3}(#{1,6})(?:[ \t]+|$)"#)
    static let quote = regex(#"^(?: {0,3}>[ \t]?)+"#)
    static let rule = regex(#"^ {0,3}([-*_])(?:[ \t]*\1){2,}[ \t]*$"#)
    static let listItem = regex(#"^([ \t]*)([-*+]|\d{1,9}[.)])([ \t]+|$)(?:(\[[ xX]\])([ \t]+|$))?"#)
    static let pipe = regex(#"\|"#)
    static let inlineCode = regex(#"(?<!`)(`+)(?!`)(.+?)(?<!`)\1(?!`)"#)
    static let link = regex(#"(!?)\[([^\]\n]*)\]\(([^)\n]*)\)"#)
    static let autolink = regex(#"<(https?://[^>\s]+)>|(?<![\w/(\[<])(https?://[^\s<>()\[\]]*[^\s<>()\[\].,;:!?'"])"#)
    static let boldItalic = regex(#"(\*\*\*|___)(?=\S)(.+?)(?<=\S)\1"#)
    static let bold = regex(#"(\*\*|__)(?=\S)(.+?)(?<=\S)\1"#)
    static let italicStar = regex(#"(?<!\*)\*(?=[^\s*])(.+?)(?<=[^\s*])\*(?!\*)"#)
    static let italicUnderscore = regex(#"(?<![\w_])_(?=[^\s_])(.+?)(?<=[^\s_])_(?![\w_])"#)
    static let strike = regex(#"~~(?=\S)(.+?)(?<=\S)~~"#)
}
