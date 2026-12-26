import AppKit
import XCTest
@testable import NotesMD
@testable import NotesMDCore

final class WritingCheckerTests: XCTestCase {
    func testDetectsEnglishSpellingAndGrammarIssues() {
        let text = "This is an test. I recieved the package yesterday."
        let issues = WritingChecker.check(text, fileKind: .markdown, ignoredWords: [])

        let ns = text as NSString
        let grammar = issues.first { ns.substring(with: $0.range) == "an" }
        XCTAssertNotNil(grammar, "Expected grammar issue for 'an test', got: \(issues)")
        XCTAssertEqual(grammar?.kind, .grammar)
        XCTAssertTrue(grammar?.suggestions.contains(where: { $0.replacement == "a" }) == true)

        let spelling = issues.first { ns.substring(with: $0.range) == "recieved" }
        XCTAssertNotNil(spelling, "Expected spelling issue for 'recieved', got: \(issues)")
        XCTAssertEqual(spelling?.kind, .spelling)
        XCTAssertTrue(spelling?.suggestions.contains(where: { $0.replacement == "received" }) == true)
    }

    func testUTF16OffsetsStayAlignedAfterEmoji() {
        let text = "🚀🎉 Launch day! I recieved the final build."
        let issues = WritingChecker.check(text, fileKind: .markdown, ignoredWords: [])

        let ns = text as NSString
        let spelling = issues.first { $0.original == "recieved" }
        XCTAssertNotNil(spelling)
        if let spelling {
            XCTAssertEqual(ns.substring(with: spelling.range), "recieved")
        }
    }

    func testSkipsCodeBlocksInlineCodeAndURLs() {
        let text = """
        # Notes

        Use `recievedVar` or visit https://example.com/recieved_path to inspect the response.

        ```swift
        let recieved = "this is an test"
        ```

        I recieved the real prose error here.
        """
        let storage = NSTextStorage(string: text)
        let styler = MarkdownStyler()
        styler.restyleAll(storage)
        let excluded = WritingChecker.excludedRanges(in: storage)

        let issues = WritingChecker.check(text, fileKind: .markdown, ignoredWords: [], excludedRanges: excluded)
        let ns = text as NSString
        let flagged = issues.map { ns.substring(with: $0.range) }

        XCTAssertFalse(flagged.contains("recievedVar"), "Inline code should not be flagged: \(flagged)")
        XCTAssertFalse(flagged.contains("recieved_path"), "URLs should not be flagged: \(flagged)")
        XCTAssertFalse(flagged.contains("an"), "Code blocks should not be flagged: \(flagged)")
        XCTAssertEqual(flagged.filter { $0 == "recieved" }.count, 1, "Only the prose typo should be flagged: \(flagged)")
    }

    func testSkipsCodeFilesEntirely() {
        let issues = WritingChecker.check("let recieved = true // this is an test", fileKind: .code, ignoredWords: [])
        XCTAssertTrue(issues.isEmpty)
    }

    func testSkipsSpanishNotesAndChecksEnglishParagraphs() {
        let spanishNote = """
        # Notas de la reunión

        Hoy revisamos el diseño de la aplicación y definimos las tareas pendientes para la próxima semana.

        - Revisar sincronización con GitHub
        - Actualizar la pantalla de configuración
        """
        let spanishIssues = WritingChecker.check(spanishNote, fileKind: .markdown, ignoredWords: [])
        XCTAssertTrue(spanishIssues.isEmpty, "Spanish notes should not be flagged: \(spanishIssues)")

        let mixedNote = """
        Hoy revisamos el diseño de la aplicación y definimos las tareas pendientes para la próxima semana.

        This is an test paragraph where I recieved a message in English.
        """
        let mixedIssues = WritingChecker.check(mixedNote, fileKind: .markdown, ignoredWords: [])
        let ns = mixedNote as NSString
        let flagged = mixedIssues.map { ns.substring(with: $0.range) }
        XCTAssertTrue(flagged.contains("recieved"), "English paragraph in mixed note should still be checked: \(flagged)")
        XCTAssertFalse(flagged.contains("diseño"), "Spanish paragraph in mixed note should be skipped: \(flagged)")
    }

    func testIgnoredWordsAreRespected() {
        let text = "We deployed UrcalabNoteEngine to production yesterday."
        let before = WritingChecker.check(text, fileKind: .markdown, ignoredWords: [])
        XCTAssertTrue(before.contains(where: { $0.original == "UrcalabNoteEngine" }))

        let after = WritingChecker.check(text, fileKind: .markdown, ignoredWords: ["UrcalabNoteEngine"])
        XCTAssertFalse(after.contains(where: { $0.original == "UrcalabNoteEngine" }))
    }

    @MainActor
    func testLayoutManagerShiftsWritingIssuesOnEdit() {
        let layout = MarkdownLayoutManager()
        let first = WritingIssue(range: NSRange(location: 2, length: 4), kind: .spelling, message: "m", original: "abcd", suggestions: [])
        let second = WritingIssue(range: NSRange(location: 10, length: 3), kind: .grammar, message: "m", original: "xyz", suggestions: [])
        let third = WritingIssue(range: NSRange(location: 20, length: 5), kind: .spelling, message: "m", original: "hello", suggestions: [])
        layout.setWritingIssues([first, second, third])

        // Edit overlapping `second` (replacing 2 chars at 10 with 5 chars -> delta +3)
        layout.adjustWritingIssues(forEditedRange: NSRange(location: 10, length: 5), changeInLength: 3)

        XCTAssertEqual(layout.writingIssues.count, 2)
        XCTAssertEqual(layout.writingIssues[0].range, NSRange(location: 2, length: 4))
        XCTAssertEqual(layout.writingIssues[1].range, NSRange(location: 23, length: 5))
    }
}
