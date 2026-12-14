import AppKit
import XCTest
@testable import NotesMD
@testable import NotesMDCore

/// Typing with everything running: autosave, the folder watcher and Git.
@MainActor
final class TypingTests: XCTestCase {
    func testCursorStaysWhereYouTypeAcrossSaves() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("notesmd-typing-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("nota.md")
        let original = "Intro con [link](a/b.md).\n\n## Qué es\n\n- **Formato:** algo largo.\n- **Portada:** otra cosa.\n- Tercero\n"
        try Data(original.utf8).write(to: file)
        for arguments in [["init", "-q", "-b", "main"], ["add", "."],
                          ["-c", "user.name=T", "-c", "user.email=t@t", "commit", "-q", "-m", "first"]] {
            let process = try Process.run(XCTUnwrap(Git.executable), arguments: ["-C", folder.path] + arguments)
            process.waitUntilExit()
        }

        _ = NSApplication.shared
        let controller = MainWindowController()
        let window = try XCTUnwrap(controller.window)
        controller.openFolder(folder, file: file)
        for _ in 0..<60 where !controller.git.isActive { try await Task.sleep(for: .milliseconds(50)) }
        let textView = try XCTUnwrap(find(in: window.contentView))
        window.makeFirstResponder(textView)
        let start = ((textView.string as NSString).range(of: "\n\n## Qué").location) + 1
        textView.setSelectedRange(NSRange(location: start, length: 0))

        var expected = start
        for character in ["a", "s", "h", "d"] {
            textView.insertText(character, replacementRange: NSRange(location: NSNotFound, length: 0))
            expected += 1
            XCTAssertEqual(textView.selectedRange().location, expected, "right after typing \(character)")
            try await Task.sleep(for: .milliseconds(1500))  // autosave, file events, git refresh
            XCTAssertEqual(textView.selectedRange().location, expected, "after a pause, following \(character)")
        }
        let line = (textView.string as NSString).substring(with: (textView.string as NSString).lineRange(for: NSRange(location: start, length: 0)))
        XCTAssertEqual(line, "ashd\n")

        // In the middle of a heading.
        let heading = (textView.string as NSString).range(of: "Qué es")
        textView.setSelectedRange(NSRange(location: heading.location + 3, length: 0))
        textView.insertText("X", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(textView.selectedRange().location, heading.location + 4)
        XCTAssertTrue(textView.string.contains("## QuéX es"))

        // Return in a list continues it, with the cursor after the new marker.
        let item = (textView.string as NSString).range(of: "otra cosa.")
        textView.setSelectedRange(NSRange(location: NSMaxRange(item), length: 0))
        textView.insertNewline(nil)
        XCTAssertEqual(textView.selectedRange().location, NSMaxRange(item) + 3)
        textView.insertText("nuevo **b**", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(textView.selectedRange().location, NSMaxRange(item) + 3 + 11)
        let stars = (textView.string as NSString).range(of: "**b**")
        XCTAssertNotNil(textView.textStorage?.attribute(.mdHidden, at: stars.location, effectiveRange: nil), "typed syntax gets styled")

        // Undo takes the edits back and keeps the styling right.
        textView.undoManager?.undo()
        XCTAssertFalse(textView.string.contains("nuevo"))
        try await Task.sleep(for: .milliseconds(1200))
        let saved = try String(contentsOf: file, encoding: .utf8)
        XCTAssertEqual(saved, textView.string, "autosave wrote what's on screen")
    }

    private func find(in view: NSView?) -> MarkdownTextView? {
        guard let view else { return nil }
        if let match = view as? MarkdownTextView { return match }
        for subview in view.subviews { if let found = find(in: subview) { return found } }
        return nil
    }
}
