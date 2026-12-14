import AppKit
import NotesMDCore

extension GitChange {
    var color: NSColor {
        switch self {
        case .untracked, .added: .systemGreen
        case .renamed: .systemTeal
        case .deleted: .systemRed
        case .modified: .systemOrange
        case .conflicted: .systemPurple
        }
    }
}

private extension NSAttributedString.Key {
    /// A diff line: "added" or "removed". The layout manager shades the whole line.
    static let diffLine = NSAttributedString.Key("notesmd.diffLine")
}

/// Read-only view of what changed in a file since the last commit.
final class DiffViewController: NSViewController {
    private let layout = DiffLayoutManager()
    private var textView: ColumnTextView!

    override func loadView() {
        let storage = NSTextStorage()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        let textView = ColumnTextView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), textContainer: container)
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.usesFindBar = true
        self.textView = textView

        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.documentView = textView
        view = scrollView
        applyThemeColors()
    }

    func applyThemeColors() {
        guard isViewLoaded else { return }
        textView.backgroundColor = Theme.background
        (view as? NSScrollView)?.backgroundColor = Theme.background
        var selected = textView.selectedTextAttributes
        selected[.backgroundColor] = Theme.palette.selection ?? .selectedTextBackgroundColor
        textView.selectedTextAttributes = selected
    }

    var textViewForFocus: NSTextView { textView }

    /// Shows the changes of `fileName`. `base` is what it's compared against; `text` is the
    /// current text ("" for a deleted file).
    func show(fileName: String, base: GitBase, text: String, deleted: Bool) async {
        _ = view
        let content: NSAttributedString
        switch base {
        case .none:
            content = Self.render(fileName: fileName, summary: "Not tracked by Git.", hunks: [])
        case .new, .committed:
            let old = base.text
            let hunks = await Task.detached { LineDiff.hunks(old: old, new: text) }.value
            let added = hunks.reduce(0) { $0 + $1.lines.filter { $0.kind == .added }.count }
            let removed = hunks.reduce(0) { $0 + $1.lines.filter { $0.kind == .removed }.count }
            let summary: String
            if deleted {
                summary = "Deleted since the last commit."
            } else if old == nil {
                summary = "New file, not committed yet."
            } else if hunks.isEmpty {
                summary = "No changes since the last commit."
            } else {
                summary = "\(added) \(added == 1 ? "line" : "lines") added, \(removed) removed since the last commit."
            }
            content = Self.render(fileName: fileName, summary: summary, hunks: hunks)
        }
        let scrolledTo = textView.enclosingScrollView?.contentView.bounds.origin ?? .zero
        let keepsPosition = textView.textStorage?.length ?? 0 > 0
        textView.textStorage?.setAttributedString(content)
        if keepsPosition { textView.scroll(scrolledTo) } else { textView.scroll(.zero) }
    }

    private static func render(fileName: String, summary: String, hunks: [LineDiff.Hunk]) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let header = Theme.paragraph()
        result.append(NSAttributedString(string: fileName + "\n", attributes: [
            .font: NSFont.systemFont(ofSize: Theme.bodySize + 3, weight: .semibold),
            .foregroundColor: Theme.text,
            .paragraphStyle: header,
        ]))
        result.append(NSAttributedString(string: summary + "\n", attributes: [
            .font: NSFont.systemFont(ofSize: Theme.bodySize - 2),
            .foregroundColor: Theme.secondaryText,
            .paragraphStyle: header,
        ]))

        let markerWidth: CGFloat = 22
        let lineStyle = NSMutableParagraphStyle()
        lineStyle.setParagraphStyle(Theme.paragraph(headIndent: markerWidth, firstLineHeadIndent: 6, lineSpacing: 2))
        lineStyle.tabStops = [NSTextTab(textAlignment: .left, location: markerWidth)]
        lineStyle.paragraphSpacingBefore = 1
        let hunkStyle = Theme.paragraph(spacingBefore: 18)

        for hunk in hunks {
            let first = hunk.lines.first?.newNumber ?? hunk.lines.first?.oldNumber ?? 1
            result.append(NSAttributedString(string: "Line \(first)\n", attributes: [
                .font: NSFont.systemFont(ofSize: Theme.bodySize - 3, weight: .medium),
                .foregroundColor: Theme.syntax,
                .paragraphStyle: hunkStyle,
            ]))
            for line in hunk.lines {
                let marker: String
                var attributes: [NSAttributedString.Key: Any] = [
                    .font: Theme.bodyFont,
                    .foregroundColor: Theme.text,
                    .paragraphStyle: lineStyle,
                ]
                switch line.kind {
                case .context:
                    marker = " "
                    attributes[.foregroundColor] = Theme.secondaryText
                case .added:
                    marker = "+"
                    attributes[.diffLine] = "added"
                case .removed:
                    marker = "−"
                    attributes[.diffLine] = "removed"
                }
                let start = result.length
                result.append(NSAttributedString(string: marker + "\t" + line.text + "\n", attributes: attributes))
                let markerColor: NSColor = line.kind == .added ? .systemGreen : line.kind == .removed ? .systemRed : Theme.syntax
                result.addAttribute(.foregroundColor, value: markerColor, range: NSRange(location: start, length: 1))
            }
        }
        return result
    }
}

/// Shades added and removed lines across the whole width of the column.
private final class DiffLayoutManager: NSLayoutManager {
    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        if let storage = textStorage {
            let characters = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
            storage.enumerateAttribute(.diffLine, in: characters) { value, range, _ in
                guard let kind = value as? String else { return }
                let color = kind == "added" ? DiffColors.added : DiffColors.removed
                color.setFill()
                enumerateLineFragments(forGlyphRange: glyphRange(forCharacterRange: range, actualCharacterRange: nil)) { fragment, _, _, _, _ in
                    fragment.offsetBy(dx: origin.x, dy: origin.y).fill()
                }
            }
        }
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }
}

/// Shades of the diff lines, outside the view controller so the layout manager can use them.
private enum DiffColors {
    static let added = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.25, green: 0.78, blue: 0.38, alpha: 0.17)
            : NSColor(srgbRed: 0.18, green: 0.68, blue: 0.30, alpha: 0.13)
    }
    static let removed = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0.95, green: 0.33, blue: 0.33, alpha: 0.17)
            : NSColor(srgbRed: 0.88, green: 0.22, blue: 0.22, alpha: 0.11)
    }
}
