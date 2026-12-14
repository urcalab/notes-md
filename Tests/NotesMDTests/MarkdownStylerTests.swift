import AppKit
import XCTest
@testable import NotesMD
@testable import NotesMDCore

final class MarkdownStylerTests: XCTestCase {
    private var styler: MarkdownStyler!
    private var storage: NSTextStorage!

    override func setUp() {
        styler = MarkdownStyler()
        storage = NSTextStorage()
        storage.delegate = styler
    }

    private func load(_ text: String) {
        replace(NSRange(location: 0, length: storage.length), with: text)
    }

    /// An edit, then the styling the editor does once the edit is done.
    private func replace(_ range: NSRange, with text: String) {
        storage.replaceCharacters(in: range, with: text)
        styler.flush(storage)
    }

    /// The text a reader sees when no line is being edited.
    private var visible: String {
        var result = ""
        let string = storage.string as NSString
        storage.enumerateAttribute(.mdHidden, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            if value == nil { result += string.substring(with: range) }
        }
        return result
    }

    private func font(at text: String) -> NSFont {
        let location = (storage.string as NSString).range(of: text).location
        return storage.attribute(.font, at: location, effectiveRange: nil) as! NSFont
    }

    private func attribute(_ key: NSAttributedString.Key, at text: String) -> Any? {
        let location = (storage.string as NSString).range(of: text).location
        return storage.attribute(key, at: location, effectiveRange: nil)
    }

    func testHeadingHidesMarkerAndGrows() {
        load("# Título\n### Sub\nTexto")
        XCTAssertEqual(visible, "Título\nSub\nTexto")
        XCTAssertGreaterThan(font(at: "Título").pointSize, font(at: "Sub").pointSize)
        XCTAssertGreaterThan(font(at: "Sub").pointSize, font(at: "Texto").pointSize)
        XCTAssertEqual(font(at: "Texto").pointSize, Theme.bodySize)
    }

    func testHashtagIsNotAHeading() {
        load("#etiqueta")
        XCTAssertEqual(visible, "#etiqueta")
    }

    func testInlineStyles() {
        load("Hola **mundo**, *cursiva*, `código` y ~~tachado~~")
        XCTAssertEqual(visible, "Hola mundo, cursiva, código y tachado")
        XCTAssertTrue(font(at: "mundo").fontDescriptor.symbolicTraits.contains(.bold))
        XCTAssertTrue(font(at: "cursiva").fontDescriptor.symbolicTraits.contains(.italic))
        XCTAssertTrue(font(at: "código").isFixedPitch)
        XCTAssertNotNil(attribute(.mdInlineCode, at: "código"))
        XCTAssertNotNil(attribute(.strikethroughStyle, at: "tachado"))
    }

    func testBoldItalicTogether() {
        load("***ambos***")
        XCTAssertEqual(visible, "ambos")
        let traits = font(at: "ambos").fontDescriptor.symbolicTraits
        XCTAssertTrue(traits.contains(.bold) && traits.contains(.italic))
    }

    func testUnderscoresInsideWordsAreNotItalic() {
        load("mi_variable_larga y _esto sí_")
        XCTAssertEqual(visible, "mi_variable_larga y esto sí")
    }

    func testCodeSpanProtectsItsContents() {
        load("`**no es negrita**`")
        XCTAssertEqual(visible, "**no es negrita**")
    }

    func testLinksShowOnlyTheirLabel() {
        load("Ver [la guía](docs/guía.md \"título\") o <https://example.com> o https://urcalab.com.")
        XCTAssertEqual(visible, "Ver la guía o https://example.com o https://urcalab.com.")
        XCTAssertEqual(attribute(.mdLink, at: "la guía") as? String, "docs/guía.md")
        XCTAssertEqual(attribute(.mdLink, at: "https://example.com") as? String, "https://example.com")
        XCTAssertEqual(attribute(.mdLink, at: "https://urcalab.com") as? String, "https://urcalab.com")
    }

    func testFencedCodeIsLeftAlone() {
        load("antes\n```swift\nlet a = **b**\n# no\n```\ndespués **sí**")
        XCTAssertEqual(visible, "antes\n```swift\nlet a = **b**\n# no\n```\ndespués sí")
        XCTAssertNotNil(attribute(.mdCodeBlock, at: "```swift"))
        XCTAssertNotNil(attribute(.mdCodeBlock, at: "let a"))
        XCTAssertNil(attribute(.mdCodeBlock, at: "antes"))
        XCTAssertNil(attribute(.mdCodeBlock, at: "después"))
    }

    func testTypingAFenceRestylesTheLinesBelow() {
        load("uno\n**dos**\ntres")
        XCTAssertEqual(visible, "uno\ndos\ntres")

        replace(NSRange(location: 0, length: 0), with: "```\n")
        XCTAssertEqual(visible, "```\nuno\n**dos**\ntres")
        XCTAssertNotNil(attribute(.mdCodeBlock, at: "tres"))

        replace(NSRange(location: 0, length: 4), with: "")
        XCTAssertEqual(visible, "uno\ndos\ntres")
        XCTAssertNil(attribute(.mdCodeBlock, at: "tres"))
    }

    func testListsAndTasks() {
        load("- uno\n1. dos\n- [x] hecho\n- [ ] pendiente")
        XCTAssertEqual(visible, "- uno\n1. dos\n[x] hecho\n[ ] pendiente")
        XCTAssertNotNil(attribute(.mdBullet, at: "- uno"))
        XCTAssertEqual(attribute(.mdTask, at: "[x]") as? Bool, true)
        XCTAssertEqual(attribute(.mdTask, at: "[ ]") as? Bool, false)
        XCTAssertNotNil(attribute(.strikethroughStyle, at: "hecho"))
        XCTAssertNil(attribute(.strikethroughStyle, at: "pendiente"))
        let style = attribute(.paragraphStyle, at: "uno") as! NSParagraphStyle
        XCTAssertGreaterThan(style.headIndent, 0)
    }

    func testQuoteAndRule() {
        load("> cita\n\n---\n")
        XCTAssertEqual(visible, "cita\n\n\n")
        XCTAssertNotNil(attribute(.mdQuote, at: "cita"))
        XCTAssertNotNil(attribute(.mdRule, at: "---"))
    }

    func testFrontMatter() {
        load("---\ntitle: **x**\n---\n# Hola")
        XCTAssertEqual(visible, "---\ntitle: **x**\n---\nHola")
        XCTAssertNotNil(attribute(.mdCodeBlock, at: "title"))
    }

    func testEditsBeforeAFlushAreAllStyled() {
        load("uno\ndos\ntres")
        storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "# ")
        storage.replaceCharacters(in: NSRange(location: 9, length: 0), with: "**x**")
        styler.flush(storage)
        XCTAssertEqual(storage.string, "# uno\ndos**x**\ntres")
        XCTAssertEqual(visible, "uno\ndosx\ntres")
    }

    func testOtherFilesAreNotStyledAsMarkdown() {
        styler.fileKind = .code
        load("# no es título\nlet x = **1**")
        XCTAssertEqual(visible, "# no es título\nlet x = **1**")
        XCTAssertTrue(font(at: "let").isFixedPitch)
    }

    func testHiddenGlyphsFollowTheActiveLine() {
        let layout = MarkdownLayoutManager()
        storage.addLayoutManager(layout)
        layout.addTextContainer(NSTextContainer(size: NSSize(width: 500, height: 10_000)))
        load("# Hola\nchao")

        func markerIsHidden() -> Bool {
            layout.ensureGlyphs(forCharacterRange: NSRange(location: 0, length: storage.length))
            return layout.propertyForGlyph(at: layout.glyphIndexForCharacter(at: 0)) == .controlCharacter
        }
        XCTAssertTrue(markerIsHidden())
        layout.setActiveRange(NSRange(location: 0, length: 7))
        XCTAssertFalse(markerIsHidden())
        layout.setActiveRange(NSRange(location: 7, length: 4))
        XCTAssertTrue(markerIsHidden())
    }
}

final class ListEditingTests: XCTestCase {
    private func newline(_ text: String) -> ListEditing.Edit? {
        // The cursor goes where the "|" is.
        let location = (text as NSString).range(of: "|").location
        let clean = text.replacingOccurrences(of: "|", with: "") as NSString
        return ListEditing.newline(in: clean, selection: NSRange(location: location, length: 0))
    }

    func testContinuesBullets() {
        XCTAssertEqual(newline("- uno|")?.text, "\n- ")
        XCTAssertEqual(newline("\t* uno|")?.text, "\n\t* ")
    }

    func testIncrementsNumbers() {
        XCTAssertEqual(newline("9. nueve|")?.text, "\n10. ")
        XCTAssertEqual(newline("1) uno|")?.text, "\n2) ")
    }

    func testContinuesTasksUnchecked() {
        XCTAssertEqual(newline("- [x] hecho|")?.text, "\n- [ ] ")
    }

    func testEmptyItemEndsTheList() {
        let edit = newline("- uno\n- |")
        XCTAssertEqual(edit, ListEditing.Edit(range: NSRange(location: 6, length: 2), text: ""))
        XCTAssertEqual(newline("- [ ] |")?.text, "")
    }

    func testContinuesQuotes() {
        XCTAssertEqual(newline("> cita|")?.text, "\n> ")
    }

    func testPlainLinesAndCursorInsideMarker() {
        XCTAssertNil(newline("texto|"))
        XCTAssertNil(newline("-| uno"))
    }

    func testIndentAndOutdent() {
        let text = "- uno\n- dos\n\t- tres" as NSString
        let all = NSRange(location: 0, length: text.length)
        let indent = ListEditing.indent(in: text, selection: all, outdent: false)
        XCTAssertEqual(indent?.map(\.range.location), [0, 6, 12])
        XCTAssertEqual(indent?.map(\.text), ["\t", "\t", "\t"])

        let outdent = ListEditing.indent(in: text, selection: all, outdent: true)
        XCTAssertEqual(outdent, [ListEditing.Edit(range: NSRange(location: 12, length: 1), text: "")])

        XCTAssertNil(ListEditing.indent(in: "texto" as NSString, selection: NSRange(location: 2, length: 0), outdent: false))
    }

    func testMapMovesTheCursorWithTheEdits() {
        let edits = [ListEditing.Edit(range: NSRange(location: 0, length: 0), text: "\t")]
        XCTAssertEqual(ListEditing.map(3, through: edits), 4)
        let removal = [ListEditing.Edit(range: NSRange(location: 0, length: 2), text: "")]
        XCTAssertEqual(ListEditing.map(1, through: removal), 0)
        XCTAssertEqual(ListEditing.map(5, through: removal), 3)
    }
}
