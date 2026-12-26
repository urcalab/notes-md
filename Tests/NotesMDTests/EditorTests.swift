import AppKit
import XCTest
@testable import NotesMD
@testable import NotesMDCore

@MainActor
final class EditorTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("notesmd-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    private func makeFile(_ name: String, _ text: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func openEditor(_ url: URL) throws -> (EditorViewController, MarkdownTextView) {
        let editor = EditorViewController()
        _ = editor.view
        XCTAssertTrue(editor.open(url))
        let textView = try XCTUnwrap(Self.find(MarkdownTextView.self, in: editor.view))
        return (editor, textView)
    }

    private static func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        for subview in view.subviews {
            if let found = find(type, in: subview) { return found }
        }
        return nil
    }

    private func type(_ text: String, in textView: NSTextView) {
        textView.setSelectedRange(NSRange(location: (textView.string as NSString).length, length: 0))
        textView.insertText(text, replacementRange: textView.selectedRange())
    }

    func testEditsAreSavedToDisk() throws {
        let url = try makeFile("nota.md", "# Hola\n")
        let (editor, textView) = try openEditor(url)
        type("Mundo", in: textView)
        editor.saveNow()
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "# Hola\nMundo")
    }

    func testSwitchingFilesSavesTheFirstOne() throws {
        let first = try makeFile("a.md", "a")
        let second = try makeFile("b.md", "b")
        let (editor, textView) = try openEditor(first)
        type("!", in: textView)
        XCTAssertTrue(editor.open(second))
        XCTAssertEqual(try String(contentsOf: first, encoding: .utf8), "a!")
        XCTAssertEqual(textView.string, "b")
    }

    func testMovingAnOpenNoteKeepsItsUnsavedEdits() throws {
        let note = try makeFile("ideas.md", "hello").canonical
        let root = folder.canonical
        let subfolder = root.appendingPathComponent("diary")
        try FileManager.default.createDirectory(at: subfolder, withIntermediateDirectories: true)
        let (editor, textView) = try openEditor(note)
        type("!", in: textView)

        let tree = FileTreeViewController()
        let window = NSWindow(contentViewController: tree)
        defer { window.close() }
        tree.setRoot(root)
        tree.onItemMoved = { editor.itemMoved(from: $0, to: $1) }
        let destination = try XCTUnwrap(FileNode.moveDestination(for: note, into: subfolder.canonical, under: root))
        try tree.moveItem(from: note, to: destination)
        editor.saveNow()

        XCTAssertEqual(editor.fileURL, destination)
        XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "hello!")
        XCTAssertFalse(FileManager.default.fileExists(atPath: note.path))
        XCTAssertTrue(tree.hasSelection)
        XCTAssertEqual(FileNode.moveDestination(for: destination, into: root, under: root), note)
        XCTAssertNil(FileNode.moveDestination(for: destination, into: subfolder.canonical, under: root))
        XCTAssertNil(FileNode.moveDestination(for: subfolder.canonical, into: subfolder.canonical, under: root))
        try Data("existing".utf8).write(to: note)
        XCTAssertNil(FileNode.moveDestination(for: destination, into: root, under: root))
    }

    func testSavingKeepsPermissions() throws {
        let url = try makeFile("privado.md", "x")
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        try EditorViewController.write("y", to: url)
        let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        XCTAssertEqual(permissions, 0o600)
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "y")
    }

    func testExternalChangesReloadOnlyWithoutUnsavedEdits() throws {
        let url = try makeFile("nota.md", "uno")
        let (editor, textView) = try openEditor(url)

        try Data("dos".utf8).write(to: url)
        editor.filesChanged([url.path])
        XCTAssertEqual(textView.string, "dos")

        type(" mío", in: textView)
        try Data("tres".utf8).write(to: url)
        editor.filesChanged([url.path])
        XCTAssertEqual(textView.string, "dos mío")
    }

    func testRefusesBinaryFiles() throws {
        let url = folder.appendingPathComponent("imagen.md")
        try Data([0x89, 0x50, 0x4E, 0x47, 0x00, 0x01]).write(to: url)
        let editor = EditorViewController()
        _ = editor.view
        XCTAssertFalse(editor.open(url))
        XCTAssertNil(editor.fileURL)
    }

    func testReturnContinuesAList() throws {
        let url = try makeFile("lista.md", "- uno")
        let (_, textView) = try openEditor(url)
        textView.setSelectedRange(NSRange(location: 5, length: 0))
        textView.insertNewline(nil)
        XCTAssertEqual(textView.string, "- uno\n- ")
        textView.insertNewline(nil)
        XCTAssertEqual(textView.string, "- uno\n")
    }

    func testCanonicalPathsMatchFSEvents() {
        XCTAssertEqual(URL(fileURLWithPath: "/tmp").canonical.path, "/private/tmp")
        XCTAssertEqual(URL(fileURLWithPath: "/tmp/no-existe-\(UUID().uuidString)/x.md").canonical.path.hasPrefix("/private/tmp/"), true)
    }

    func testThemeChangeRestylesTheText() throws {
        _ = NSApplication.shared
        let url = try makeFile("tema.md", "# Título\ntexto [link](x)")
        let (_, textView) = try openEditor(url)
        defer { ThemeSettings.palette = .system }

        ThemeSettings.palette = .emerald
        let storage = try XCTUnwrap(textView.textStorage)
        let text = (textView.string as NSString).range(of: "texto")
        let link = (textView.string as NSString).range(of: "link")
        XCTAssertTrue(storage.attribute(.foregroundColor, at: text.location, effectiveRange: nil) as? NSColor === Palette.emerald.text)
        XCTAssertTrue(storage.attribute(.foregroundColor, at: link.location, effectiveRange: nil) as? NSColor === Palette.emerald.link)
        XCTAssertTrue(textView.backgroundColor === Palette.emerald.background)

        ThemeSettings.palette = .paper
        XCTAssertTrue(storage.attribute(.foregroundColor, at: text.location, effectiveRange: nil) as? NSColor === Palette.paper.text)
    }

    func testThemesHaveUniqueNamesAndFallBackToDefault() {
        XCTAssertEqual(Set(Palette.all.map(\.id)).count, Palette.all.count)
        XCTAssertEqual(Palette.named("nope").id, Palette.system.id)
        XCTAssertEqual(Palette.named(nil).id, Palette.system.id)
    }

    func testRenamingAFolderFollowsTheOpenFile() throws {
        let file = URL(fileURLWithPath: "/a/notas/sub/x.md")
        XCTAssertEqual(file.moved(from: URL(fileURLWithPath: "/a/notas"), to: URL(fileURLWithPath: "/a/ideas"))?.path, "/a/ideas/sub/x.md")
        XCTAssertNil(file.moved(from: URL(fileURLWithPath: "/a/not"), to: URL(fileURLWithPath: "/a/b")))
        XCTAssertEqual(file.moved(from: file, to: URL(fileURLWithPath: "/a/y.md"))?.path, "/a/y.md")
    }

    func testMarkdownLinkFormattingAndParsing() {
        XCTAssertEqual(MarkdownLink.markdown(label: "Docs", url: "https://example.com"), "[Docs](https://example.com)")
        XCTAssertEqual(MarkdownLink.markdown(label: "", url: "https://example.com/guide"), "https://example.com/guide")
        XCTAssertEqual(
            MarkdownLink.markdown(label: "", url: "https://en.wikipedia.org/wiki/Swift_(language)"),
            "<https://en.wikipedia.org/wiki/Swift_(language)>"
        )
        XCTAssertEqual(MarkdownLink.markdown(label: "", url: "notes/ideas.md"), "[notes/ideas.md](notes/ideas.md)")
        XCTAssertEqual(MarkdownLink.markdown(label: "Note", url: "my folder/idea.md"), "[Note](<my folder/idea.md>)")
        XCTAssertEqual(MarkdownLink.markdown(label: "Docs", url: "   "), "")

        XCTAssertEqual(MarkdownLink.clipboardURL(from: " https://urcalab.com/path \n"), "https://urcalab.com/path")
        XCTAssertEqual(MarkdownLink.clipboardURL(from: "mailto:hi@example.com"), "mailto:hi@example.com")
        XCTAssertNil(MarkdownLink.clipboardURL(from: "just some text"))
        XCTAssertNil(MarkdownLink.clipboardURL(from: "https://a.com\nhttps://b.com"))

        let sample = "See [guide](https://example.com) and ![pic](a.png)" as NSString
        let insideLabel = sample.range(of: "guide")
        let existing = MarkdownLink.existing(in: sample, selection: NSRange(location: insideLabel.location + 2, length: 0))
        XCTAssertEqual(existing, MarkdownLink.Existing(range: sample.range(of: "[guide](https://example.com)"), label: "guide", url: "https://example.com"))
        let afterLink = NSMaxRange(sample.range(of: "[guide](https://example.com)"))
        XCTAssertNil(MarkdownLink.existing(in: sample, selection: NSRange(location: afterLink, length: 0)))
        let insideImage = sample.range(of: "pic")
        XCTAssertNil(MarkdownLink.existing(in: sample, selection: NSRange(location: insideImage.location, length: 0)))
    }

    func testInsertAndEditLinkInEditorAndControlKOpensPopover() throws {
        _ = NSApplication.shared
        let url = try makeFile("links.md", "Visit site soon")
        let (editor, textView) = try openEditor(url)
        let window = NSWindow(contentViewController: editor)
        defer { window.close() }
        window.makeFirstResponder(textView)

        let site = (textView.string as NSString).range(of: "site")
        textView.setSelectedRange(site)
        textView.applyLink(label: "site", url: "https://example.com", replacing: site)
        XCTAssertEqual(textView.string, "Visit [site](https://example.com) soon")
        let storage = try XCTUnwrap(textView.textStorage)
        let styled = (textView.string as NSString).range(of: "site")
        XCTAssertEqual(storage.attribute(.mdLink, at: styled.location, effectiveRange: nil) as? String, "https://example.com")

        textView.undoManager?.undo()
        XCTAssertEqual(textView.string, "Visit site soon")

        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [.control],
            timestamp: 0,
            windowNumber: window.windowNumber,
            context: nil,
            characters: "\u{0b}",
            charactersIgnoringModifiers: "k",
            isARepeat: false,
            keyCode: 40
        ))
        textView.setSelectedRange(site)
        textView.keyDown(with: event)
        let popover = try XCTUnwrap(textView.activeLinkPopoverController)
        _ = popover.view
        XCTAssertEqual(popover.labelField.stringValue, "site")
        popover.urlField.stringValue = "https://urcalab.com"
        popover.onSubmit?(popover.labelField.stringValue, popover.urlField.stringValue)
        XCTAssertEqual(textView.string, "Visit [site](https://urcalab.com) soon")

        // Pressing Ctrl+K inside an existing link pre-fills both fields for editing.
        let inside = (textView.string as NSString).range(of: "site")
        textView.setSelectedRange(NSRange(location: inside.location + 1, length: 0))
        textView.keyDown(with: event)
        let editPopover = try XCTUnwrap(textView.activeLinkPopoverController)
        _ = editPopover.view
        XCTAssertEqual(editPopover.labelField.stringValue, "site")
        XCTAssertEqual(editPopover.urlField.stringValue, "https://urcalab.com")
        editPopover.onSubmit?("Urcalab", "https://urcalab.com/notes")
        XCTAssertEqual(textView.string, "Visit [Urcalab](https://urcalab.com/notes) soon")
    }
}

@MainActor
final class FileTreeTests: XCTestCase {
    func testTreeFollowsChangesOnDisk() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("notesmd-sidebar-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("sub"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let sidebar = FileTreeViewController()
        let window = NSWindow(contentViewController: sidebar)  // the outline only expands rows in a window
        sidebar.setRoot(folder.canonical)

        let added = folder.appendingPathComponent("sub/nuevo.md")
        XCTAssertNil(sidebar.select(added))
        try Data().write(to: added)
        sidebar.refresh(changedPaths: [added.canonical.path])
        XCTAssertNotNil(sidebar.select(added), "a new file shows up after FSEvents reports it")

        let removedPath = added.canonical.path
        try FileManager.default.removeItem(at: added)
        sidebar.refresh(changedPaths: [removedPath])
        XCTAssertNil(sidebar.select(added), "a deleted file goes away")
        window.close()
    }

    func testTrashingTheSelectedFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("notesmd-trash-\(UUID().uuidString)").canonical
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("borrar-\(UUID().uuidString).md")
        try Data("x".utf8).write(to: file)
        let tree = FileTreeViewController()
        let window = NSWindow(contentViewController: tree)
        defer { window.close() }
        tree.setRoot(folder)
        var removed: [URL] = []
        tree.onItemWillBeRemoved = { removed.append($0) }

        XCTAssertFalse(tree.trashSelection(), "nothing selected")
        XCTAssertNotNil(tree.select(file))
        XCTAssertTrue(tree.trashSelection())
        XCTAssertEqual(removed, [file], "the editor is told first, so it can save and close the file")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertNil(tree.select(file), "gone from the tree")
        // It went to the Trash, not away for good.
        let trash = try FileManager.default.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
        let trashed = trash.appendingPathComponent(file.lastPathComponent)
        XCTAssertTrue(FileManager.default.fileExists(atPath: trashed.path))
        try? FileManager.default.removeItem(at: trashed)
    }

    func testNewFileGetsAUniqueName() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("notesmd-sidebar-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let sidebar = FileTreeViewController()
        _ = sidebar.view
        sidebar.setRoot(folder.canonical)
        var opened: [String] = []
        sidebar.onOpenFile = { opened.append($0.lastPathComponent) }

        sidebar.createItem(directory: false)
        sidebar.createItem(directory: false)
        XCTAssertEqual(opened, ["Untitled.md", "Untitled 2.md"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("Untitled 2.md").path))
    }
}
