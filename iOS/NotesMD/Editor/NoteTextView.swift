import NotesMDCore
import UIKit

/// A UITextView on TextKit 1 with the shared Markdown styler and layout manager: syntax shows
/// only on the line being edited, tasks are checkboxes and images show in the note.
final class NoteTextView: UITextView {
    let styler = MarkdownStyler()
    let markdownLayout = MarkdownLayoutManager()

    init() {
        let storage = NSTextStorage()
        storage.delegate = styler
        storage.addLayoutManager(markdownLayout)
        let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        markdownLayout.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
        textContainerInset = UIEdgeInsets(top: 8, left: 14, bottom: 80, right: 14)
        alwaysBounceVertical = true
        keyboardDismissMode = .interactive
        autocorrectionType = .default
        spellCheckingType = WritingSettings.isEnabled ? .no : .default
        smartQuotesType = .no
        smartDashesType = .no
        smartInsertDeleteType = .no
        dataDetectorTypes = []
        styler.onCharactersEdited = { [weak markdownLayout] range, delta in
            markdownLayout?.adjustWritingIssues(forEditedRange: range, changeInLength: delta)
        }
        applyTheme()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func load(_ text: String) {
        styler.reset()
        textStorage.setAttributedString(NSAttributedString(string: text))
        styler.flush(textStorage)
        typingAttributes = Theme.bodyAttributes
        selectedRange = NSRange(location: 0, length: 0)
        updateActiveLines()
    }

    /// Styles what the last edit changed. Called once each edit is complete.
    func didEdit() {
        styler.flush(textStorage)
        typingAttributes = Theme.bodyAttributes
    }

    func applyTheme() {
        backgroundColor = Theme.background
        tintColor = Theme.palette.id == Palette.system.id ? nil : Theme.accent
        typingAttributes = Theme.bodyAttributes
        styler.restyleAll(textStorage)
        setNeedsDisplay()
    }

    /// Syntax shows on the lines with the cursor, and only while editing.
    func updateActiveLines() {
        guard isFirstResponder else {
            markdownLayout.setActiveRange(NSRange(location: 0, length: 0))
            return
        }
        let text = textStorage.string as NSString
        guard selectedRange.location <= text.length else { return }
        markdownLayout.setActiveRange(text.paragraphRange(for: selectedRange))
    }

    // MARK: Editing helpers (undoable, like typing)

    func replace(_ range: NSRange, with text: String) {
        guard let start = position(from: beginningOfDocument, offset: range.location),
              let end = position(from: start, offset: range.length),
              let textRange = textRange(from: start, to: end) else { return }
        replace(textRange, withText: text)
    }

    func replaceAllKeepingCursor(with text: String) {
        let selection = selectedRange
        replace(NSRange(location: 0, length: textStorage.length), with: text)
        let length = (text as NSString).length
        selectedRange = NSRange(location: min(selection.location, length), length: 0)
    }

    /// Inserts text on its own line at the cursor.
    func insertBlock(_ block: String) {
        let text = textStorage.string as NSString
        let range = selectedRange
        var insertion = block
        if range.location > 0, text.character(at: range.location - 1) != 0x0A { insertion = "\n" + insertion }
        if NSMaxRange(range) < text.length, text.character(at: NSMaxRange(range)) != 0x0A { insertion += "\n" }
        replace(range, with: insertion)
    }

    /// Adds `prefix` to the cursor's line, or takes it away if the line already has it. Any of
    /// `replacing` already there is swapped for it.
    func toggleLinePrefix(_ prefix: String, replacing others: [String]) {
        let text = textStorage.string as NSString
        let line = text.lineRange(for: NSRange(location: selectedRange.location, length: 0))
        let content = text.substring(with: line)
        let indent = content.prefix { $0 == " " || $0 == "\t" }
        let rest = content.dropFirst(indent.count)
        let start = line.location + (indent as NSString).length
        if rest.hasPrefix(prefix) {
            replace(NSRange(location: start, length: (prefix as NSString).length), with: "")
        } else if let existing = others.first(where: { rest.hasPrefix($0) }) {
            replace(NSRange(location: start, length: (existing as NSString).length), with: prefix)
        } else {
            replace(NSRange(location: start, length: 0), with: prefix)
        }
    }

    /// Plain → # → ## → ### → plain.
    func cycleHeading() {
        let text = textStorage.string as NSString
        let line = text.lineRange(for: NSRange(location: selectedRange.location, length: 0))
        let content = text.substring(with: line)
        let hashes = content.prefix { $0 == "#" }.count
        let marker = hashes > 0 && content.dropFirst(hashes).hasPrefix(" ") ? hashes + 1 : 0
        let next = marker == 0 ? "# " : (hashes < 3 ? String(repeating: "#", count: hashes + 1) + " " : "")
        replace(NSRange(location: line.location, length: marker), with: next)
    }

    func wrapSelection(with marker: String) {
        let text = textStorage.string as NSString
        let selection = selectedRange
        let length = (marker as NSString).length
        let inner = text.substring(with: selection)
        replace(selection, with: marker + inner + marker)
        selectedRange = NSRange(location: selection.location + length, length: selection.length)
    }

    var isInCodeBlock: Bool {
        guard textStorage.length > 0 else { return false }
        let lineStart = (textStorage.string as NSString).lineRange(for: NSRange(location: selectedRange.location, length: 0)).location
        guard lineStart < textStorage.length else { return false }
        return textStorage.attribute(.mdCodeBlock, at: lineStart, effectiveRange: nil) != nil
    }

    // MARK: Hit testing

    /// The character drawn under `point`, or nil over empty space.
    private func characterIndex(at point: CGPoint) -> Int? {
        let inContainer = CGPoint(x: point.x - textContainerInset.left, y: point.y - textContainerInset.top)
        let glyph = markdownLayout.glyphIndex(for: inContainer, in: textContainer, fractionOfDistanceThroughGlyph: nil)
        guard glyph < markdownLayout.numberOfGlyphs else { return nil }
        let rect = markdownLayout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer)
        // A finger is less precise than a pointer.
        guard rect.insetBy(dx: -10, dy: -6).contains(inContainer) else { return nil }
        return markdownLayout.characterIndexForGlyph(at: glyph)
    }

    /// The task box under `point`, and whether it's checked.
    func taskRange(at point: CGPoint) -> (NSRange, Bool)? {
        guard let index = characterIndex(at: point) else { return nil }
        var range = NSRange()
        guard let checked = textStorage.attribute(.mdTask, at: index, effectiveRange: &range) as? Bool else { return nil }
        return (range, checked)
    }

    func link(at point: CGPoint) -> String? {
        characterIndex(at: point).flatMap { textStorage.attribute(.mdLink, at: $0, effectiveRange: nil) as? String }
    }

    func writingIssue(at point: CGPoint) -> WritingIssue? {
        characterIndex(at: point).flatMap { markdownLayout.writingIssue(at: $0) }
    }

    func applyWritingSuggestion(_ suggestion: WritingIssue.Suggestion, for issue: WritingIssue) {
        let length = textStorage.length
        guard issue.range.location <= length else { return }
        let clamped = NSRange(location: issue.range.location, length: min(issue.range.length, length - issue.range.location))
        replace(clamped, with: suggestion.replacement)
        selectedRange = NSRange(location: clamped.location + (suggestion.replacement as NSString).length, length: 0)
    }

    func rect(for range: NSRange) -> CGRect {
        let length = textStorage.length
        guard length > 0 else { return CGRect(x: bounds.midX, y: bounds.midY, width: 1, height: 1) }
        let location = min(range.location, length - 1)
        let clamped = NSRange(location: location, length: max(1, min(range.length, length - location)))
        let glyphs = markdownLayout.glyphRange(forCharacterRange: clamped, actualCharacterRange: nil)
        let bounding = markdownLayout.boundingRect(forGlyphRange: glyphs, in: textContainer)
        return bounding.offsetBy(dx: textContainerInset.left, dy: textContainerInset.top)
    }

    var imageLinks: [String] {
        var links: [String] = []
        textStorage.enumerateAttribute(.mdImage, in: NSRange(location: 0, length: textStorage.length)) { value, _, _ in
            if let link = value as? String { links.append(link) }
        }
        return links
    }
}
