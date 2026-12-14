import AppKit
import NotesMDCore
import UniformTypeIdentifiers

/// A text view that keeps its text in a readable column, centered when the window is wide.
class ColumnTextView: NSTextView {
    override func setFrameSize(_ newSize: NSSize) {
        let horizontal = max(Theme.minHorizontalInset, ((newSize.width - Theme.maxTextWidth) / 2).rounded(.down))
        if textContainerInset.width != horizontal {
            textContainerInset = NSSize(width: horizontal, height: Theme.verticalInset)
        }
        super.setFrameSize(newSize)
    }
}

/// The editing surface: a plain-text NSTextView with the few Markdown behaviors a WYSIWYG
/// editor needs (checkboxes, links, lists, bold and italic), and marks in the left margin for
/// the lines changed since the last commit.
final class MarkdownTextView: ColumnTextView {
    var markdownEnabled = true
    var onOpenLink: ((String) -> Void)?
    var onFocusChange: ((Bool) -> Void)?
    var onChangeMarkerClick: (() -> Void)?
    /// Stores a dropped or pasted image and returns the Markdown that links to it, or nil.
    var onImageDrop: ((ImageSource) -> String?)?

    var changeMarkers = LineDiff.Markers() {
        didSet { if changeMarkers != oldValue { needsDisplay = true } }
    }

    // MARK: Change markers

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        drawChangeMarkers(in: rect)
    }

    /// The x of the change bars: in the left margin, just before the text.
    private var markerX: CGFloat { textContainerOrigin.x - 10 }

    private func drawChangeMarkers(in dirtyRect: NSRect) {
        guard !changeMarkers.markers.isEmpty, let layoutManager else { return }
        let length = (string as NSString).length
        let origin = textContainerOrigin
        for marker in changeMarkers.markers {
            let start = changeMarkers.offset(ofLine: marker.lines.lowerBound, length: length)
            let end = changeMarkers.offset(ofLine: marker.lines.upperBound, length: length)
            var lines = lineRect(from: start, to: end, layoutManager)
            guard !lines.isNull else { continue }
            lines = lines.offsetBy(dx: 0, dy: origin.y)
            switch marker.kind {
            case .added, .modified:
                let bar = NSRect(x: markerX, y: lines.minY + 1, width: 3, height: max(lines.height - 2, 4))
                guard bar.intersects(dirtyRect) else { continue }
                (marker.kind == .added ? NSColor.systemGreen : NSColor.systemOrange).setFill()
                NSBezierPath(roundedRect: bar, xRadius: 1.5, yRadius: 1.5).fill()
            case .deleted:
                // A small wedge at the top of the line that followed the removed ones.
                let y = start >= length && !lines.isNull ? lines.maxY : lines.minY
                let wedge = NSBezierPath()
                wedge.move(to: NSPoint(x: markerX - 1, y: y - 4))
                wedge.line(to: NSPoint(x: markerX + 5, y: y))
                wedge.line(to: NSPoint(x: markerX - 1, y: y + 4))
                wedge.close()
                guard wedge.bounds.intersects(dirtyRect) else { continue }
                NSColor.systemRed.setFill()
                wedge.fill()
            }
        }
    }

    /// The rect (in container coordinates, full height of the lines) of the characters
    /// `start..<end`; for an empty range, the line where `start` is.
    private func lineRect(from start: Int, to end: Int, _ layoutManager: NSLayoutManager) -> NSRect {
        let length = (string as NSString).length
        if length == 0 || start >= length {
            let extra = layoutManager.extraLineFragmentUsedRect
            if !extra.isEmpty { return extra }
            guard length > 0 else { return .null }
            let glyph = layoutManager.glyphIndexForCharacter(at: length - 1)
            return layoutManager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
        }
        let characters = NSRange(location: start, length: max(end - start, 1))
        let glyphs = layoutManager.glyphRange(forCharacterRange: characters, actualCharacterRange: nil)
        var rect = NSRect.null
        layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { _, used, _, _, _ in
            rect = rect.union(used)
        }
        return rect
    }

    // MARK: Focus

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocusChange?(true) }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { onFocusChange?(false) }
        return accepted
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if !changeMarkers.markers.isEmpty, point.x < textContainerOrigin.x, point.x > markerX - 12 {
            onChangeMarkerClick?()
            return
        }
        if markdownEnabled, let storage = textStorage, let index = characterIndex(under: point) {
            var taskRange = NSRange()
            if let checked = storage.attribute(.mdTask, at: index, effectiveRange: &taskRange) as? Bool {
                toggleTask(taskRange, checked: checked)
                return
            }
            if event.modifierFlags.contains(.command), let link = storage.attribute(.mdLink, at: index, effectiveRange: nil) as? String {
                onOpenLink?(link)
                return
            }
        }
        super.mouseDown(with: event)
    }

    /// The character drawn under `point`, or nil when the point is over empty space.
    private func characterIndex(under point: NSPoint) -> Int? {
        guard let layoutManager, let textContainer else { return nil }
        let origin = textContainerOrigin
        let inContainer = NSPoint(x: point.x - origin.x, y: point.y - origin.y)
        let glyph = layoutManager.glyphIndex(for: inContainer, in: textContainer, fractionOfDistanceThroughGlyph: nil)
        guard glyph < layoutManager.numberOfGlyphs else { return nil }
        let rect = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer)
        guard rect.insetBy(dx: -1, dy: 0).contains(inContainer) else { return nil }
        return layoutManager.characterIndexForGlyph(at: glyph)
    }

    private func toggleTask(_ range: NSRange, checked: Bool) {
        let mark = NSRange(location: range.location + 1, length: 1)
        let replacement = checked ? " " : "x"
        guard shouldChangeText(in: mark, replacementString: replacement) else { return }
        textStorage?.replaceCharacters(in: mark, with: replacement)
        didChangeText()
        undoManager?.setActionName(checked ? "Uncheck Task" : "Check Task")
    }

    // MARK: Images

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        var types = super.acceptableDragTypes
        for type in [NSPasteboard.PasteboardType.fileURL, .png, .tiff] where !types.contains(type) {
            types.append(type)
        }
        return types
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let operation = super.draggingEntered(sender)
        return acceptsImages(from: sender.draggingPasteboard) ? .copy : operation
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let operation = super.draggingUpdated(sender)
        return acceptsImages(from: sender.draggingPasteboard) ? .copy : operation
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let sources = Self.images(on: sender.draggingPasteboard, preferText: false)
        guard acceptsImages(from: sender.draggingPasteboard), !sources.isEmpty else {
            return super.performDragOperation(sender)
        }
        let location = characterIndexForInsertion(at: convert(sender.draggingLocation, from: nil))
        window?.makeFirstResponder(self)
        return insertImages(sources, replacing: NSRange(location: location, length: 0))
    }

    override func paste(_ sender: Any?) {
        // Image files copied in Finder, or image data with no text (a screenshot, an image
        // copied from Preview or a browser). Text keeps pasting as text.
        let sources = Self.images(on: .general, preferText: true)
        if markdownEnabled, onImageDrop != nil, !sources.isEmpty, insertImages(sources, replacing: selectedRange()) {
            return
        }
        super.paste(sender)
    }

    private func acceptsImages(from pasteboard: NSPasteboard) -> Bool {
        markdownEnabled && isEditable && onImageDrop != nil && !Self.images(on: pasteboard, preferText: false).isEmpty
    }

    /// Images on a pasteboard: image files first, else image data. With `preferText`, image
    /// data alongside text (like a file's icon next to its name) is ignored.
    static func images(on pasteboard: NSPasteboard, preferText: Bool) -> [ImageSource] {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        let files = urls.filter { UTType(filenameExtension: $0.pathExtension)?.conforms(to: .image) == true }
        if !files.isEmpty { return files.map { .file($0) } }
        guard urls.isEmpty, !(preferText && pasteboard.string(forType: .string) != nil) else { return [] }
        if let png = pasteboard.data(forType: .png) { return [.data(png, type: .png)] }
        if let tiff = pasteboard.data(forType: .tiff) { return [.data(tiff, type: .tiff)] }
        return []
    }

    /// Inserts a link to each image, each on its own line.
    @discardableResult
    func insertImages(_ sources: [ImageSource], replacing range: NSRange) -> Bool {
        guard let onImageDrop else { return false }
        let links = sources.compactMap(onImageDrop)
        guard !links.isEmpty else { return false }
        let text = string as NSString
        var insertion = links.joined(separator: "\n")
        if range.location > 0, text.character(at: range.location - 1) != 0x0A { insertion = "\n" + insertion }
        let end = NSMaxRange(range)
        if end < text.length, text.character(at: end) != 0x0A { insertion += "\n" }
        insertText(insertion, replacementRange: range)
        undoManager?.setActionName(links.count == 1 ? "Insert Image" : "Insert Images")
        return true
    }

    // MARK: Lists

    override func insertNewline(_ sender: Any?) {
        guard markdownEnabled, !isInCodeBlock,
              let edit = ListEditing.newline(in: string as NSString, selection: selectedRange())
        else {
            super.insertNewline(sender)
            return
        }
        insertText(edit.text, replacementRange: edit.range)
    }

    override func insertTab(_ sender: Any?) {
        if !indentListItems(outdent: false) { super.insertTab(sender) }
    }

    override func insertBacktab(_ sender: Any?) {
        if !indentListItems(outdent: true) { super.insertBacktab(sender) }
    }

    private func indentListItems(outdent: Bool) -> Bool {
        guard markdownEnabled, !isInCodeBlock, let storage = textStorage,
              let edits = ListEditing.indent(in: string as NSString, selection: selectedRange(), outdent: outdent)
        else { return false }
        guard !edits.isEmpty else { return true }
        let selection = selectedRange()
        let ranges = edits.map { NSValue(range: $0.range) }
        guard shouldChangeText(inRanges: ranges, replacementStrings: edits.map(\.text)) else { return true }
        storage.beginEditing()
        for edit in edits.reversed() {
            storage.replaceCharacters(in: edit.range, with: edit.text)
        }
        storage.endEditing()
        didChangeText()
        let start = ListEditing.map(selection.location, through: edits)
        let end = ListEditing.map(NSMaxRange(selection), through: edits)
        setSelectedRange(NSRange(location: start, length: max(0, end - start)))
        return true
    }

    private var isInCodeBlock: Bool {
        guard let storage = textStorage, storage.length > 0 else { return false }
        let lineStart = (string as NSString).lineRange(for: NSRange(location: selectedRange().location, length: 0)).location
        guard lineStart < storage.length else { return false }
        return storage.attribute(.mdCodeBlock, at: lineStart, effectiveRange: nil) != nil
    }

    // MARK: Bold and italic

    @objc func toggleBoldMarkdown(_ sender: Any?) {
        wrapSelection(with: "**")
    }

    @objc func toggleItalicMarkdown(_ sender: Any?) {
        wrapSelection(with: "*")
    }

    /// Wraps the selection in `marker`, or unwraps it if it's already wrapped.
    private func wrapSelection(with marker: String) {
        let text = string as NSString
        let selection = selectedRange()
        let length = (marker as NSString).length
        let inner = text.substring(with: selection)
        if selection.location >= length, NSMaxRange(selection) + length <= text.length,
           text.substring(with: NSRange(location: selection.location - length, length: length)) == marker,
           text.substring(with: NSRange(location: NSMaxRange(selection), length: length)) == marker {
            let outer = NSRange(location: selection.location - length, length: selection.length + 2 * length)
            insertText(inner, replacementRange: outer)
            setSelectedRange(NSRange(location: outer.location, length: selection.length))
        } else {
            insertText(marker + inner + marker, replacementRange: selection)
            setSelectedRange(NSRange(location: selection.location + length, length: selection.length))
        }
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        switch item.action {
        case #selector(toggleBoldMarkdown(_:)), #selector(toggleItalicMarkdown(_:)):
            return markdownEnabled && isEditable
        default:
            return super.validateUserInterfaceItem(item)
        }
    }
}
