#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// Fonts, colors and spacing of the editor. Colors come from the theme chosen in Settings
/// (`palette`), and each has light and dark variants.
public enum Theme {
    /// The current theme. Set by `ThemeSettings` on the main thread, read while styling and
    /// drawing, also on the main thread.
    nonisolated(unsafe) public static var palette = Palette.system

    #if os(iOS)
    public static let bodySize: CGFloat = 17
    #else
    public static let bodySize: CGFloat = 15
    #endif
    public static let maxTextWidth: CGFloat = 700
    public static let minHorizontalInset: CGFloat = 40
    public static let verticalInset: CGFloat = 36
    public static let lineSpacing: CGFloat = 4
    public static let codeLineSpacing: CGFloat = 2
    public static let tabInterval: CGFloat = 24
    public static let quoteIndent: CGFloat = 18
    public static let codeBlockPadding: CGFloat = 14

    // MARK: Fonts

    public static var bodyFont: PlatformFont { .systemFont(ofSize: bodySize) }
    public static var codeFont: PlatformFont { codeFont(size: bodySize - 1.5) }

    public static func codeFont(size: CGFloat) -> PlatformFont {
        .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    public static func headingFont(level: Int) -> PlatformFont {
        let scale: [CGFloat] = [1.85, 1.5, 1.27, 1.12, 1.0, 1.0]
        let size = (bodySize * scale[min(max(level, 1), 6) - 1]).rounded()
        return .systemFont(ofSize: size, weight: level <= 3 ? .bold : .semibold)
    }

    public static func headingSpacing(level: Int) -> CGFloat {
        level <= 2 ? 14 : 8
    }

    // MARK: Colors

    public static var background: PlatformColor { palette.background }
    public static var text: PlatformColor { palette.text }
    public static var secondaryText: PlatformColor { palette.secondaryText }
    public static var syntax: PlatformColor { palette.syntax }
    public static var link: PlatformColor { palette.link }
    public static var accent: PlatformColor { palette.accent }
    public static var codeBackground: PlatformColor { palette.codeBackground }
    public static var quoteBar: PlatformColor { palette.quoteBar }
    public static var rule: PlatformColor { palette.rule }
    public static var checkboxBorder: PlatformColor { palette.checkboxBorder }
    public static var spellingUnderline: PlatformColor {
        #if canImport(AppKit)
        PlatformColor.dynamic(
            light: PlatformColor(srgbRed: 0.86, green: 0.22, blue: 0.20, alpha: 0.88),
            dark: PlatformColor(srgbRed: 0.98, green: 0.42, blue: 0.40, alpha: 0.90)
        )
        #else
        PlatformColor.dynamic(
            light: PlatformColor(red: 0.86, green: 0.22, blue: 0.20, alpha: 0.88),
            dark: PlatformColor(red: 0.98, green: 0.42, blue: 0.40, alpha: 0.90)
        )
        #endif
    }
    public static var grammarUnderline: PlatformColor {
        #if canImport(AppKit)
        PlatformColor.dynamic(
            light: PlatformColor(srgbRed: 0.14, green: 0.48, blue: 0.88, alpha: 0.86),
            dark: PlatformColor(srgbRed: 0.38, green: 0.68, blue: 1.0, alpha: 0.90)
        )
        #else
        PlatformColor.dynamic(
            light: PlatformColor(red: 0.14, green: 0.48, blue: 0.88, alpha: 0.86),
            dark: PlatformColor(red: 0.38, green: 0.68, blue: 1.0, alpha: 0.90)
        )
        #endif
    }

    // MARK: Paragraphs and attribute sets

    public static func paragraph(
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

    public static var bodyAttributes: [NSAttributedString.Key: Any] {
        [.font: bodyFont, .foregroundColor: text, .paragraphStyle: paragraph()]
    }

    /// Plain monospaced text, for files that aren't Markdown or prose.
    public static var plainCodeAttributes: [NSAttributedString.Key: Any] {
        [.font: codeFont, .foregroundColor: text, .paragraphStyle: paragraph(lineSpacing: codeLineSpacing)]
    }

    public enum BlockEdge { case top, bottom }

    /// Attributes of a code block line. The fences get extra space, which falls inside the
    /// block's background, so the code doesn't touch its edges.
    public static func codeBlockAttributes(color: PlatformColor, edge: BlockEdge? = nil) -> [NSAttributedString.Key: Any] {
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
    public static func width(of string: String, font: PlatformFont = bodyFont) -> CGFloat {
        guard !string.isEmpty else { return 0 }
        return (string as NSString).size(withAttributes: [.font: font, .paragraphStyle: paragraph()]).width
    }
}
