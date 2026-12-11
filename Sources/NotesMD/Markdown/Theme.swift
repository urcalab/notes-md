import AppKit

/// Fonts, colors and spacing of the editor. Colors come from the theme chosen in Settings
/// (`palette`), and each has light and dark variants.
enum Theme {
    /// The current theme. Set by `ThemeSettings` on the main thread, read while styling and
    /// drawing, also on the main thread.
    nonisolated(unsafe) static var palette = Palette.system

    static let bodySize: CGFloat = 15
    static let maxTextWidth: CGFloat = 700
    static let minHorizontalInset: CGFloat = 40
    static let verticalInset: CGFloat = 36
    static let lineSpacing: CGFloat = 4
    static let codeLineSpacing: CGFloat = 2
    static let tabInterval: CGFloat = 24
    static let quoteIndent: CGFloat = 18
    static let codeBlockPadding: CGFloat = 14

    // MARK: Fonts

    static var bodyFont: NSFont { .systemFont(ofSize: bodySize) }
    static var codeFont: NSFont { codeFont(size: bodySize - 1.5) }

    static func codeFont(size: CGFloat) -> NSFont {
        .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    static func headingFont(level: Int) -> NSFont {
        let scale: [CGFloat] = [1.85, 1.5, 1.27, 1.12, 1.0, 1.0]
        let size = (bodySize * scale[min(max(level, 1), 6) - 1]).rounded()
        return .systemFont(ofSize: size, weight: level <= 3 ? .bold : .semibold)
    }

    static func headingSpacing(level: Int) -> CGFloat {
        level <= 2 ? 14 : 8
    }

    // MARK: Colors

    static var background: NSColor { palette.background }
    static var text: NSColor { palette.text }
    static var secondaryText: NSColor { palette.secondaryText }
    static var syntax: NSColor { palette.syntax }
    static var link: NSColor { palette.link }
    static var accent: NSColor { palette.accent }
    static var codeBackground: NSColor { palette.codeBackground }
    static var quoteBar: NSColor { palette.quoteBar }
    static var rule: NSColor { palette.rule }
    static var checkboxBorder: NSColor { palette.checkboxBorder }

    // MARK: Paragraphs and attribute sets

    static func paragraph(
        headIndent: CGFloat = 0,
        firstLineHeadIndent: CGFloat = 0,
        tailIndent: CGFloat = 0,
        spacingBefore: CGFloat = 0,
        lineSpacing: CGFloat = Theme.lineSpacing
    ) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        style.headIndent = headIndent
        style.firstLineHeadIndent = firstLineHeadIndent
        style.tailIndent = tailIndent
        style.paragraphSpacingBefore = spacingBefore
        style.tabStops = []
        style.defaultTabInterval = tabInterval
        return style
    }

    static var bodyAttributes: [NSAttributedString.Key: Any] {
        [.font: bodyFont, .foregroundColor: text, .paragraphStyle: paragraph()]
    }

    /// Plain monospaced text, for files that aren't Markdown or prose.
    static var plainCodeAttributes: [NSAttributedString.Key: Any] {
        [.font: codeFont, .foregroundColor: text, .paragraphStyle: paragraph(lineSpacing: codeLineSpacing)]
    }

    enum BlockEdge { case top, bottom }

    /// Attributes of a code block line. The fences get extra space, which falls inside the
    /// block's background, so the code doesn't touch its edges.
    static func codeBlockAttributes(color: NSColor, edge: BlockEdge? = nil) -> [NSAttributedString.Key: Any] {
        let style = NSMutableParagraphStyle()
        style.setParagraphStyle(paragraph(
            headIndent: codeBlockPadding,
            firstLineHeadIndent: codeBlockPadding,
            tailIndent: -codeBlockPadding,
            lineSpacing: codeLineSpacing
        ))
        if edge == .top { style.paragraphSpacingBefore = 6 }
        if edge == .bottom { style.paragraphSpacing = 4 }
        return [.font: codeFont, .foregroundColor: color, .mdCodeBlock: true, .paragraphStyle: style]
    }

    /// Width of `string` as laid out in a body paragraph, tabs included.
    static func width(of string: String, font: NSFont = bodyFont) -> CGFloat {
        guard !string.isEmpty else { return 0 }
        return (string as NSString).size(withAttributes: [.font: font, .paragraphStyle: paragraph()]).width
    }
}
