import AppKit

/// Turns the styler's attributes into what the reader sees.
///
/// Syntax marked `.mdHidden` is laid out with zero width and not drawn, except on the active
/// lines (the ones that hold the selection), so the Markdown being edited is always visible.
/// Hidden glyphs stay in the line, rather than becoming null glyphs, so a line that starts with
/// hidden syntax still counts as the first line of its paragraph for indentation. Bullets are
/// drawn as `•`, tasks as checkboxes, and code, quotes and rules get their backgrounds here.
final class MarkdownLayoutManager: NSLayoutManager, NSLayoutManagerDelegate {
    /// Characters of the paragraphs that hold the selection; empty when the editor isn't focused.
    private(set) var activeRange = NSRange(location: 0, length: 0)
    /// The image a `![alt](path)` line links to, if it can be shown.
    var imageProvider: ((String) -> NSImage?)?

    static let imageMaxHeight: CGFloat = 520
    static let imageGap: CGFloat = 8

    override init() {
        super.init()
        delegate = self
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func setActiveRange(_ range: NSRange) {
        guard range != activeRange else { return }
        let old = activeRange
        activeRange = range
        invalidate(old)
        invalidate(range)
    }

    private func invalidate(_ range: NSRange) {
        guard let length = textStorage?.length, range.location < length else { return }
        let clamped = NSRange(location: range.location, length: min(range.length, length - range.location))
        guard clamped.length > 0 else { return }
        invalidateGlyphs(forCharacterRange: clamped, changeInLength: 0, actualCharacterRange: nil)
        invalidateLayout(forCharacterRange: clamped, actualCharacterRange: nil)
        invalidateDisplay(forCharacterRange: clamped)
    }

    private func isActive(_ index: Int) -> Bool {
        NSLocationInRange(index, activeRange)
    }

    // MARK: Glyphs

    func layoutManager(
        _ layoutManager: NSLayoutManager,
        shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
        properties: UnsafePointer<NSLayoutManager.GlyphProperty>,
        characterIndexes: UnsafePointer<Int>,
        font: NSFont,
        forGlyphRange glyphRange: NSRange
    ) -> Int {
        guard let storage = layoutManager.textStorage, glyphRange.length > 0 else { return 0 }
        let count = glyphRange.length
        let first = characterIndexes[0]
        let characters = NSRange(location: first, length: characterIndexes[count - 1] - first + 1)

        var hasMarkup = false
        storage.enumerateAttributes(in: characters) { attributes, _, stop in
            if attributes[.mdHidden] != nil || attributes[.mdBullet] != nil || attributes[.mdTask] != nil || attributes[.mdImage] != nil {
                hasMarkup = true
                stop.pointee = true
            }
        }
        guard hasMarkup else { return 0 }

        var newGlyphs = Array(UnsafeBufferPointer(start: glyphs, count: count))
        var newProperties = Array(UnsafeBufferPointer(start: properties, count: count))
        let bullet = Self.glyph(for: "•", in: font)
        let space = Self.glyph(for: " ", in: font)
        for i in 0..<count {
            let index = characterIndexes[i]
            if let bullet, storage.attribute(.mdBullet, at: index, effectiveRange: nil) != nil {
                newGlyphs[i] = bullet
                continue
            }
            guard !isActive(index) else { continue }
            if storage.attribute(.mdHidden, at: index, effectiveRange: nil) != nil || hasImage(at: index, storage) {
                newProperties[i] = .controlCharacter
            } else if let space, storage.attribute(.mdTask, at: index, effectiveRange: nil) != nil {
                // Keep the width of "[ ]" (monospaced) and draw a checkbox over it.
                newGlyphs[i] = space
            }
        }
        layoutManager.setGlyphs(newGlyphs, properties: newProperties, characterIndexes: characterIndexes, font: font, forGlyphRange: glyphRange)
        return count
    }

    func layoutManager(
        _ layoutManager: NSLayoutManager,
        shouldUse action: NSLayoutManager.ControlCharacterAction,
        forControlCharacterAt index: Int
    ) -> NSLayoutManager.ControlCharacterAction {
        guard !isActive(index), let storage = layoutManager.textStorage,
              storage.attribute(.mdHidden, at: index, effectiveRange: nil) != nil || hasImage(at: index, storage)
        else { return action }
        return .zeroAdvancement
    }

    // MARK: Images

    /// Whether the character belongs to an image line whose image can be shown.
    private func hasImage(at index: Int, _ storage: NSTextStorage) -> Bool {
        guard let link = storage.attribute(.mdImage, at: index, effectiveRange: nil) as? String else { return false }
        return imageProvider?(link) != nil
    }

    /// The size an image is shown at: its own, made to fit the text column and a maximum height.
    private func displaySize(of image: NSImage, in container: NSTextContainer) -> NSSize {
        let available = max(40, container.size.width - 2 * container.lineFragmentPadding)
        let scale = min(1, available / max(image.size.width, 1), Self.imageMaxHeight / max(image.size.height, 1))
        return NSSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
    }

    /// The image line in `characters`, if any: its range and its image.
    private func imageLine(in characters: NSRange, _ storage: NSTextStorage) -> (range: NSRange, image: NSImage)? {
        var found: (NSRange, NSImage)?
        storage.enumerateAttribute(.mdImage, in: characters) { value, range, stop in
            guard let link = value as? String, let image = imageProvider?(link) else { return }
            var whole = NSRange()
            _ = storage.attribute(.mdImage, at: range.location, longestEffectiveRange: &whole, in: NSRange(location: 0, length: storage.length))
            found = (whole, image)
            stop.pointee = true
        }
        return found
    }

    /// Makes room under an image line for its image. When the line is being edited its
    /// Markdown shows too, above the image.
    func layoutManager(
        _ layoutManager: NSLayoutManager,
        shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>,
        lineFragmentUsedRect: UnsafeMutablePointer<NSRect>,
        baselineOffset: UnsafeMutablePointer<CGFloat>,
        in textContainer: NSTextContainer,
        forGlyphRange glyphRange: NSRange
    ) -> Bool {
        guard imageProvider != nil, let storage = layoutManager.textStorage else { return false }
        let characters = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
        guard let (line, image) = imageLine(in: characters, storage) else { return false }
        // Only the last fragment of the line (it may wrap while being edited) gets the image.
        guard NSMaxRange(characters) >= NSMaxRange(line) else { return false }
        let size = displaySize(of: image, in: textContainer)
        let room = size.height + 2 * Self.imageGap
        if isActive(line.location) {
            lineFragmentRect.pointee.size.height += room
            lineFragmentUsedRect.pointee.size.height += room
        } else {
            // The Markdown is hidden: the line is just the image.
            lineFragmentRect.pointee.size.height = room
            lineFragmentUsedRect.pointee.size.height = room
            baselineOffset.pointee = room - Self.imageGap
        }
        return true
    }

    private func drawImages(_ storage: NSTextStorage, _ characters: NSRange, _ container: NSTextContainer, _ origin: NSPoint) {
        guard imageProvider != nil else { return }
        var drawn = Set<Int>()
        storage.enumerateAttribute(.mdImage, in: characters) { value, range, _ in
            guard value != nil, let (line, image) = imageLine(in: range, storage), drawn.insert(line.location).inserted else { return }
            let lastGlyph = glyphIndexForCharacter(at: max(line.location, NSMaxRange(line) - 1))
            let fragment = lineFragmentRect(forGlyphAt: lastGlyph, effectiveRange: nil)
            let size = displaySize(of: image, in: container)
            let frame = NSRect(
                x: origin.x + fragment.minX + container.lineFragmentPadding,
                y: origin.y + fragment.maxY - Self.imageGap - size.height,
                width: size.width,
                height: size.height
            )
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: frame, xRadius: 6, yRadius: 6).addClip()
            image.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high])
            NSGraphicsContext.restoreGraphicsState()
        }
    }

    /// Lays out the image lines again, after images changed on disk.
    func invalidateImages() {
        guard let storage = textStorage else { return }
        storage.enumerateAttribute(.mdImage, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard value != nil else { return }
            invalidate(range)
        }
    }

    private static func glyph(for character: String, in font: NSFont) -> CGGlyph? {
        var characters = Array(character.utf16)
        var glyphs = [CGGlyph](repeating: 0, count: characters.count)
        guard CTFontGetGlyphsForCharacters(font as CTFont, &characters, &glyphs, characters.count), glyphs[0] != 0 else {
            return nil
        }
        return glyphs[0]
    }

    // MARK: Drawing

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        if let storage = textStorage, let container = textContainers.first {
            let characters = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
            drawCodeBlocks(storage, characters, origin)
            drawInlineCode(storage, characters, container, origin)
            drawQuotes(storage, characters, origin)
            drawRules(storage, characters, origin)
        }
        // Selection and text background colors go on top of the decorations.
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        if let storage = textStorage, let container = textContainers.first {
            let characters = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
            drawCheckboxes(storage, characters, container, origin)
            drawImages(storage, characters, container, origin)
        }
    }

    private func drawCodeBlocks(_ storage: NSTextStorage, _ characters: NSRange, _ origin: NSPoint) {
        let all = NSRange(location: 0, length: storage.length)
        var drawn = Set<Int>()
        storage.enumerateAttribute(.mdCodeBlock, in: characters) { value, range, _ in
            guard value != nil else { return }
            // Draw the whole block, so a partial redraw keeps the rounded shape.
            var block = NSRange()
            _ = storage.attribute(.mdCodeBlock, at: range.location, longestEffectiveRange: &block, in: all)
            guard drawn.insert(block.location).inserted else { return }
            var rect = NSRect.null
            enumerateLineFragments(forGlyphRange: glyphRange(forCharacterRange: block, actualCharacterRange: nil)) { fragment, _, _, _, _ in
                rect = rect.union(fragment)
            }
            guard !rect.isNull else { return }
            Theme.codeBackground.setFill()
            NSBezierPath(roundedRect: rect.offsetBy(dx: origin.x, dy: origin.y), xRadius: 6, yRadius: 6).fill()
        }
    }

    private func drawInlineCode(_ storage: NSTextStorage, _ characters: NSRange, _ container: NSTextContainer, _ origin: NSPoint) {
        storage.enumerateAttribute(.mdInlineCode, in: characters) { value, range, _ in
            guard value != nil, let font = storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont else { return }
            let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let noSelection = NSRange(location: NSNotFound, length: 0)
            enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: noSelection, in: container) { rect, _ in
                // Fit the box to the code font, not to the whole line (which may be taller).
                let fragment = self.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
                let baseline = fragment.minY + self.location(forGlyphAt: glyphs.location).y
                let top = baseline - font.ascender - 2
                let height = font.ascender - font.descender + 4
                let box = NSRect(x: rect.minX - 3, y: max(rect.minY, top), width: rect.width + 6, height: height)
                Theme.codeBackground.setFill()
                NSBezierPath(roundedRect: box.offsetBy(dx: origin.x, dy: origin.y), xRadius: 4, yRadius: 4).fill()
            }
        }
    }

    private func drawQuotes(_ storage: NSTextStorage, _ characters: NSRange, _ origin: NSPoint) {
        storage.enumerateAttribute(.mdQuote, in: characters) { value, range, _ in
            guard value != nil else { return }
            enumerateLineFragments(forGlyphRange: glyphRange(forCharacterRange: range, actualCharacterRange: nil)) { fragment, _, _, _, _ in
                let bar = NSRect(x: fragment.minX + 4, y: fragment.minY, width: 3, height: fragment.height)
                Theme.quoteBar.setFill()
                NSBezierPath(roundedRect: bar.offsetBy(dx: origin.x, dy: origin.y), xRadius: 1.5, yRadius: 1.5).fill()
            }
        }
    }

    private func drawRules(_ storage: NSTextStorage, _ characters: NSRange, _ origin: NSPoint) {
        storage.enumerateAttribute(.mdRule, in: characters) { value, range, _ in
            guard value != nil, !isActive(range.location) else { return }
            enumerateLineFragments(forGlyphRange: glyphRange(forCharacterRange: range, actualCharacterRange: nil)) { fragment, used, _, _, _ in
                let y = (fragment.minY + (fragment.height - Theme.lineSpacing) / 2).rounded() + 0.5
                let line = NSRect(x: fragment.minX + 5, y: y, width: fragment.width - 10, height: 1)
                Theme.rule.setFill()
                line.offsetBy(dx: origin.x, dy: origin.y).fill()
            }
        }
    }

    private func drawCheckboxes(_ storage: NSTextStorage, _ characters: NSRange, _ container: NSTextContainer, _ origin: NSPoint) {
        storage.enumerateAttribute(.mdTask, in: characters) { value, range, _ in
            guard let checked = value as? Bool, !isActive(range.location) else { return }
            let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let bounds = boundingRect(forGlyphRange: glyphs, in: container)
            let fragment = lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
            let baseline = fragment.minY + location(forGlyphAt: glyphs.location).y
            let side: CGFloat = 14
            let midY = baseline - Theme.bodyFont.capHeight / 2
            let box = NSRect(x: bounds.midX - side / 2, y: midY - side / 2, width: side, height: side)
                .offsetBy(dx: origin.x, dy: origin.y)
            let path = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: 3.5, yRadius: 3.5)
            if checked {
                Theme.accent.setFill()
                path.fill()
                let mark = NSBezierPath()
                mark.move(to: NSPoint(x: box.minX + side * 0.27, y: box.minY + side * 0.52))
                mark.line(to: NSPoint(x: box.minX + side * 0.44, y: box.minY + side * 0.70))
                mark.line(to: NSPoint(x: box.minX + side * 0.74, y: box.minY + side * 0.32))
                mark.lineWidth = 1.7
                mark.lineCapStyle = .round
                mark.lineJoinStyle = .round
                NSColor.white.setStroke()
                mark.stroke()
            } else {
                path.lineWidth = 1.2
                Theme.checkboxBorder.setStroke()
                path.stroke()
            }
        }
    }
}
