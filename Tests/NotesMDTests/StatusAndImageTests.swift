import AppKit
import XCTest
@testable import NotesMD
@testable import NotesMDCore

final class TextStatisticsTests: XCTestCase {
    func testCountsWordsNotSyntax() {
        let storage = NSTextStorage()
        let styler = MarkdownStyler()
        storage.delegate = styler
        storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "# Hola mundo\n\nUn **texto** con [un enlace](https://example.com/largo/camino) y `código`.")
        styler.flush(storage)
        XCTAssertEqual(TextStatistics.words(in: storage, range: NSRange(location: 0, length: storage.length)), 9)
        XCTAssertEqual(TextStatistics.words(in: "año-nuevo, ñandú; 3.5 km"), 5)
        XCTAssertEqual(TextStatistics.words(in: ""), 0)
    }

    func testPosition() {
        let text = "uno\ndos 🎉 tres\n" as NSString
        XCTAssertEqual(TextStatistics.position(of: 0, in: text), "Ln 1, Col 1")
        XCTAssertEqual(TextStatistics.position(of: 3, in: text), "Ln 1, Col 4")
        XCTAssertEqual(TextStatistics.position(of: 4, in: text), "Ln 2, Col 1")
        let afterEmoji = text.range(of: " tres").location
        XCTAssertEqual(TextStatistics.position(of: afterEmoji, in: text), "Ln 2, Col 6", "an emoji is one column")
        XCTAssertEqual(TextStatistics.position(of: text.length, in: text), "Ln 3, Col 1")
    }

    func testLabels() {
        XCTAssertEqual(TextStatistics.wordsLabel(selected: nil, total: 1), "1 word")
        XCTAssertEqual(TextStatistics.wordsLabel(selected: nil, total: 0), "0 words")
        XCTAssertEqual(TextStatistics.wordsLabel(selected: 3, total: 12), "3 of 12 words")
    }
}

final class ImageTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("notesmd-images-\(UUID().uuidString)").canonical
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("notes"), withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    static func png(width: Int = 40, height: Int = 20) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.systemGreen.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }

    func testImagesFromElsewhereAreCopiedNextToTheNote() throws {
        let note = folder.appendingPathComponent("notes/idea.md")
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("Captura de pantalla \(UUID().uuidString).png")
        try Self.png().write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }

        let first = try ImageImporter.store(.file(outside), forNote: note, root: folder)
        let second = try ImageImporter.store(.file(outside), forNote: note, root: folder)
        XCTAssertEqual(first.deletingLastPathComponent().path, folder.appendingPathComponent("notes/assets").path)
        XCTAssertFalse(first.lastPathComponent.contains(" "), "spaces become dashes")
        XCTAssertNotEqual(first, second, "a second copy gets its own name")
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
        XCTAssertEqual(ImageImporter.markdown(for: first, fromNote: note), "![\(first.deletingPathExtension().lastPathComponent)](assets/\(first.lastPathComponent))")
    }

    func testImagesInsideTheFolderAreLinkedWhereTheyAre() throws {
        let note = folder.appendingPathComponent("notes/idea.md")
        let image = folder.appendingPathComponent("fotos de viaje/playa.png")
        try FileManager.default.createDirectory(at: image.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Self.png().write(to: image)
        let stored = try ImageImporter.store(.file(image), forNote: note, root: folder)
        XCTAssertEqual(stored, image.canonical)
        XCTAssertEqual(ImageImporter.markdown(for: stored, fromNote: note), "![playa](../fotos%20de%20viaje/playa.png)")
    }

    func testPastedImageDataIsSavedAsPNG() throws {
        let note = folder.appendingPathComponent("notes/idea.md")
        let tiff = NSImage(data: Self.png())!.tiffRepresentation!
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let stored = try ImageImporter.store(.data(tiff, type: .tiff), forNote: note, root: folder, now: date)
        XCTAssertEqual(stored.pathExtension, "png")
        XCTAssertTrue(stored.lastPathComponent.hasPrefix("image-"))
        XCTAssertNotNil(NSImage(contentsOf: stored))
    }

    func testResolvesImageLinks() {
        let base = URL(fileURLWithPath: "/notes/day")
        XCTAssertEqual(ImageStore.fileURL(for: "assets/a%20b.png", relativeTo: base)?.path, "/notes/day/assets/a b.png")
        XCTAssertEqual(ImageStore.fileURL(for: "../x.png", relativeTo: base)?.path, "/notes/x.png")
        XCTAssertEqual(ImageStore.fileURL(for: "/abs/y.png", relativeTo: base)?.path, "/abs/y.png")
        XCTAssertNil(ImageStore.fileURL(for: "https://example.com/z.png", relativeTo: base), "remote images aren't fetched")
    }

    func testOnlyImagesAloneOnTheirLineAreShown() {
        let storage = NSTextStorage()
        let styler = MarkdownStyler()
        storage.delegate = styler
        storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "![sola](a.png)\ntexto ![dentro](b.png)\n![<con espacio>](<c d.png> \"t\")")
        styler.flush(storage)
        let string = storage.string as NSString
        XCTAssertEqual(storage.attribute(.mdImage, at: 0, effectiveRange: nil) as? String, "a.png")
        XCTAssertNil(storage.attribute(.mdImage, at: string.range(of: "![dentro]").location, effectiveRange: nil))
        XCTAssertEqual(storage.attribute(.mdImage, at: string.range(of: "![<con").location, effectiveRange: nil) as? String, "c d.png")
    }

    func testImageLineMakesRoomForTheImage() throws {
        let storage = NSTextStorage()
        let styler = MarkdownStyler()
        storage.delegate = styler
        let layout = MarkdownLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 600, height: 100_000))
        layout.addTextContainer(container)
        storage.replaceCharacters(in: NSRange(location: 0, length: 0), with: "antes\n![x](x.png)\ndespués")
        styler.flush(storage)

        func lineHeight() -> CGFloat {
            layout.invalidateImages()
            layout.ensureLayout(for: container)
            let glyph = layout.glyphIndexForCharacter(at: (storage.string as NSString).range(of: "![x]").location)
            return layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).height
        }
        let textOnly = lineHeight()
        let image = NSImage(size: NSSize(width: 1200, height: 600))
        layout.imageProvider = { $0 == "x.png" ? image : nil }
        let withImage = lineHeight()
        // 1200 × 600 shrinks to the column: 590 wide (600 minus padding), so 295 tall.
        XCTAssertEqual(withImage, 295 + 2 * MarkdownLayoutManager.imageGap, accuracy: 1)
        XCTAssertGreaterThan(withImage, textOnly)

        layout.setActiveRange((storage.string as NSString).paragraphRange(for: NSRange(location: 7, length: 0)))
        XCTAssertGreaterThan(lineHeight(), withImage, "editing the line shows its Markdown above the image")
    }
}

@MainActor
final class EditorStatusAndImageTests: XCTestCase {
    func testStatusBarAndDroppedImages() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("notesmd-editor-\(UUID().uuidString)").canonical
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let note = folder.appendingPathComponent("nota.md")
        try Data("# Título\n\nUna **nota** corta.".utf8).write(to: note)

        let editor = EditorViewController()
        _ = editor.view
        editor.folderURL = folder
        XCTAssertTrue(editor.open(note))
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(editor.statusText.words, "4 words")
        XCTAssertEqual(editor.statusText.position, "Ln 1, Col 1")

        let textView = try XCTUnwrap(find(MarkdownTextView.self, in: editor.view))
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("foto-\(UUID().uuidString).png")
        try ImageTests.png().write(to: outside)
        defer { try? FileManager.default.removeItem(at: outside) }
        let end = (textView.string as NSString).length
        XCTAssertTrue(textView.insertImages([.file(outside)], replacing: NSRange(location: end, length: 0)))
        let name = outside.deletingPathExtension().lastPathComponent
        XCTAssertTrue(textView.string.hasSuffix("corta.\n![\(name)](assets/\(outside.lastPathComponent))"), textView.string)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("assets/\(outside.lastPathComponent)").path))

        textView.undoManager?.undo()
        XCTAssertEqual(textView.string, "# Título\n\nUna **nota** corta.", "inserting an image is one undo step")
        editor.saveNow()
    }

    private func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let match = view as? T { return match }
        for subview in view.subviews {
            if let found = find(type, in: subview) { return found }
        }
        return nil
    }
}
