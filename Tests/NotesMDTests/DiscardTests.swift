import AppKit
import XCTest
@testable import NotesMD
@testable import NotesMDCore

/// Discarding changes, against a real repository in a temporary folder.
@MainActor
final class DiscardTests: XCTestCase {
    private var folder: URL!
    private var trashed: [URL] = []

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("notesmd-discard-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("notas"), withIntermediateDirectories: true)
        folder = folder.canonical
        try git("init", "-q", "-b", "main")
        try write("notas/[borrador] día 1.md", "original\n")
        try write("borrar.md", "se queda\n")
        try write("viejo.md", "renombrar\n")
        try git("add", ".")
        try git("-c", "user.name=T", "-c", "user.email=t@t", "commit", "-q", "-m", "first")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        for url in trashed { try? FileManager.default.removeItem(at: url) }
    }

    @discardableResult
    private func git(_ arguments: String...) throws -> String {
        let process = Process()
        process.executableURL = try XCTUnwrap(Git.executable)
        process.arguments = ["-C", folder.path] + arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "git \(arguments.joined(separator: " "))")
        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }

    private func write(_ path: String, _ text: String) throws {
        try Data(text.utf8).write(to: folder.appendingPathComponent(path))
    }

    private func read(_ path: String) throws -> String {
        try String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8)
    }

    private func exists(_ path: String) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent(path).path)
    }

    /// The file in the Trash with this name, if any. Remembered, to clean it up afterwards.
    private func inTrash(_ name: String) throws -> URL? {
        let trash = try FileManager.default.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
        let url = trash.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        trashed.append(url)
        return url
    }

    func testDiscardEachKindOfChange() async throws {
        let unique = UUID().uuidString.prefix(8)
        try write("notas/[borrador] día 1.md", "mi versión \(unique)\n")
        try git("rm", "-q", "borrar.md")
        try git("mv", "viejo.md", "nuevo.md")
        try write("añadido.md", "nuevo\n")
        try git("add", "añadido.md")
        try write("suelto \(unique).md", "sin seguimiento\n")

        let monitor = GitMonitor()
        await monitor.open(folder)
        let repository = try XCTUnwrap(monitor.repository)
        let status = monitor.status
        let modified = folder.appendingPathComponent("notas/[borrador] día 1.md")
        XCTAssertEqual(status.change(at: modified.path), .modified)
        XCTAssertEqual(status.originalPath(of: folder.appendingPathComponent("nuevo.md").path), folder.appendingPathComponent("viejo.md").path)

        // Modified: back to the commit, with a copy of my version in the Trash.
        try await DiscardChanges.perform(modified, change: .modified, original: nil, in: repository)
        XCTAssertEqual(try read("notas/[borrador] día 1.md"), "original\n", "brackets and accents are taken literally")
        let copy = try XCTUnwrap(try inTrash("[borrador] día 1 (discarded).md"))
        XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), "mi versión \(unique)\n")

        // Deleted: it comes back.
        try await DiscardChanges.perform(folder.appendingPathComponent("borrar.md"), change: .deleted, original: nil, in: repository)
        XCTAssertEqual(try read("borrar.md"), "se queda\n")

        // Renamed: the old name comes back, the new one goes away.
        let renamed = folder.appendingPathComponent("nuevo.md")
        try await DiscardChanges.perform(renamed, change: .renamed, original: folder.appendingPathComponent("viejo.md"), in: repository)
        XCTAssertTrue(exists("viejo.md"))
        XCTAssertFalse(exists("nuevo.md"))
        _ = try inTrash("nuevo (discarded).md")

        // Added: out of the index and into the Trash.
        try await DiscardChanges.perform(folder.appendingPathComponent("añadido.md"), change: .added, original: nil, in: repository)
        XCTAssertFalse(exists("añadido.md"))
        _ = try inTrash("añadido.md")

        // Untracked: into the Trash.
        try await DiscardChanges.perform(folder.appendingPathComponent("suelto \(unique).md"), change: .untracked, original: nil, in: repository)
        XCTAssertFalse(exists("suelto \(unique).md"))
        XCTAssertNotNil(try inTrash("suelto \(unique).md"))

        XCTAssertEqual(try git("status", "--porcelain"), "", "the work tree matches the last commit again")
    }

    func testDiscardFromTheWindowReloadsTheOpenNote() async throws {
        try write("borrar.md", "cambiado\n")
        _ = NSApplication.shared
        let controller = MainWindowController()
        let file = folder.appendingPathComponent("borrar.md")
        controller.openFolder(folder, file: file)
        for _ in 0..<60 where controller.git.status.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(controller.git.status.change(at: file.path), .modified)
        let textView = try XCTUnwrap(find(MarkdownTextView.self, in: controller.editor.view))
        XCTAssertEqual(textView.string, "cambiado\n")

        // An edit that hasn't been saved yet goes in the Trash copy too.
        textView.setSelectedRange(NSRange(location: 8, length: 0))
        textView.insertText(" más", replacementRange: NSRange(location: NSNotFound, length: 0))
        await controller.discard(file, change: .modified)

        XCTAssertEqual(textView.string, "se queda\n", "the open note shows the committed text")
        XCTAssertTrue(controller.git.status.isEmpty)
        let copy = try XCTUnwrap(try inTrash("borrar (discarded).md"))
        XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), "cambiado más\n")
    }

    func testConfirmationText() {
        let url = URL(fileURLWithPath: "/r/nota.md")
        XCTAssertEqual(DiscardChanges.confirmation(for: url, change: .modified, isFolder: false).button, "Discard Changes")
        XCTAssertEqual(DiscardChanges.confirmation(for: url, change: .untracked, isFolder: false).button, "Move to Trash")
        XCTAssertTrue(DiscardChanges.confirmation(for: url, change: .untracked, isFolder: true).detail.hasPrefix("This folder"))
        XCTAssertEqual(DiscardChanges.confirmation(for: url, change: .deleted, isFolder: false).button, "Restore")
        XCTAssertFalse(DiscardChanges.isAvailable(for: .conflicted))
    }

    private func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        for subview in view.subviews {
            if let found = find(type, in: subview) { return found }
        }
        return nil
    }
}
