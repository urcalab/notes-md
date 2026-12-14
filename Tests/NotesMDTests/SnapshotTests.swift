import AppKit
import XCTest
@testable import NotesMD
@testable import NotesMDCore

/// Renders the main window to PNG files for a visual check. Skipped unless NOTESMD_SNAPSHOT_DIR
/// names the folder to write them to:
///
///     NOTESMD_SNAPSHOT_DIR=/tmp/notesmd swift test --filter SnapshotTests
@MainActor
final class SnapshotTests: XCTestCase {
    func testRenderWindow() async throws {
        guard let output = ProcessInfo.processInfo.environment["NOTESMD_SNAPSHOT_DIR"] else {
            throw XCTSkip("Set NOTESMD_SNAPSHOT_DIR to render snapshots")
        }
        let outputURL = URL(fileURLWithPath: output)
        try FileManager.default.createDirectory(at: outputURL, withIntermediateDirectories: true)

        // A repository with a commit, then some changes: an edited file, a new one.
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("notesmd-snapshot-\(UUID().uuidString)")
        let notes = folder.appendingPathComponent("Notes")
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("Projects"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = notes.appendingPathComponent("Guide.md")
        try Data(Self.committed.utf8).write(to: file)
        try Data("# Ideas\n".utf8).write(to: notes.appendingPathComponent("ideas.md"))
        try Data("hello\n".utf8).write(to: folder.appendingPathComponent("readme.txt"))
        for arguments in [["init", "-q", "-b", "main"], ["add", "."],
                          ["-c", "user.name=T", "-c", "user.email=t@t", "commit", "-q", "-m", "first"]] {
            let process = try Process.run(XCTUnwrap(Git.executable), arguments: ["-C", folder.path] + arguments)
            process.waitUntilExit()
        }
        try Data(Self.sample.utf8).write(to: file)
        try FileManager.default.createDirectory(at: notes.appendingPathComponent("assets"), withIntermediateDirectories: true)
        try Self.picture().write(to: notes.appendingPathComponent("assets/sketch.png"))
        try Data("# Ideas\n\nMore.\n".utf8).write(to: notes.appendingPathComponent("ideas.md"))
        try Data("New.\n".utf8).write(to: notes.appendingPathComponent("draft.md"))

        _ = NSApplication.shared
        UserDefaults.standard.set([notes.canonical.path], forKey: "expandedFolders")
        let controller = MainWindowController()
        let window = try XCTUnwrap(controller.window)
        window.setFrame(NSRect(x: 0, y: 0, width: 1100, height: 900), display: false)
        controller.openFolder(folder, file: file)
        try await waitUntil { controller.git.isActive && !controller.git.status.isEmpty }
        try await Task.sleep(for: .milliseconds(300))

        let textView = try XCTUnwrap(find(MarkdownTextView.self, in: window.contentView))
        let outline = try XCTUnwrap(find(NSOutlineView.self, in: window.contentView))
        XCTAssertFalse(textView.changeMarkers.markers.isEmpty, "the editor marks the changed lines")
        let statusBar = try XCTUnwrap(find(StatusBarView.self, in: controller.editor.view))
        XCTAssertTrue(statusBar.wordsText.hasSuffix("words"), statusBar.wordsText)
        try render(statusBar, to: outputURL.appendingPathComponent("statusbar.png"))
        let actions = try XCTUnwrap(find(NSStackView.self, in: controller.sidebar.view) { $0.arrangedSubviews.count == 3 })
        try render(actions, to: outputURL.appendingPathComponent("sidebar-actions.png"))
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            window.appearance = NSAppearance(named: appearance)
            window.makeFirstResponder(nil)
            try render(textView, to: outputURL.appendingPathComponent("editor-\(name).png"))
            try render(outline, to: outputURL.appendingPathComponent("sidebar-\(name).png"))
        }

        // Cursor on the link: that line's syntax shows.
        window.appearance = NSAppearance(named: .aqua)
        window.makeFirstResponder(textView)
        let link = (textView.string as NSString).range(of: "link")
        textView.setSelectedRange(NSRange(location: link.location, length: 0))
        try render(textView, to: outputURL.appendingPathComponent("editor-editing.png"))

        // Each theme, light and dark.
        window.makeFirstResponder(nil)
        defer { ThemeSettings.palette = .system }
        for palette in Palette.all {
            ThemeSettings.palette = palette
            for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                window.appearance = NSAppearance(named: appearance)
                try render(textView, to: outputURL.appendingPathComponent("theme-\(palette.id)-\(name).png"))
            }
        }
        ThemeSettings.palette = .system
        window.appearance = NSAppearance(named: .aqua)

        let settings = SettingsWindowController()
        ThemeSettings.palette = .emerald
        let settingsView = try XCTUnwrap(settings.window?.contentView)
        settingsView.layoutSubtreeIfNeeded()
        (settings.window?.contentViewController as? SettingsViewController)?.view.needsDisplay = true
        try render(settingsView, to: outputURL.appendingPathComponent("settings.png"))
        ThemeSettings.palette = .system

        // The Changes tab and the comparison with the last commit.
        controller.showChangesList(nil)
        let changes = try XCTUnwrap(find(NSTableView.self, in: controller.sidebar.changes.view))
        try render(changes, to: outputURL.appendingPathComponent("changes.png"))
        controller.toggleComparison(nil)
        try await Task.sleep(for: .milliseconds(500))
        let diff = try XCTUnwrap(find(ColumnTextView.self, in: controller.editor.view) { !($0 is MarkdownTextView) })
        XCTAssertTrue(diff.string.contains("lines added"), diff.string)
        try render(diff, to: outputURL.appendingPathComponent("diff.png"))
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<100 where !condition() {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(condition(), "timed out")
    }

    /// Draws one view. (Caching the window or its panes comes out blank for their layer-backed
    /// scroll views, so the document views are drawn directly.)
    private func render(_ view: NSView, to url: URL) throws {
        view.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
    }

    private func find<T: NSView>(_ type: T.Type, in view: NSView?, where accept: (T) -> Bool = { _ in true }) -> T? {
        guard let view else { return nil }
        if let match = view as? T, accept(match) { return match }
        for subview in view.subviews {
            if let found = find(type, in: subview, where: accept) { return found }
        }
        return nil
    }

    /// A small drawing for the sample's image line.
    static func picture() -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1200, pixelsHigh: 500, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGradient(starting: NSColor(srgbRed: 0.27, green: 0.88, blue: 0.65, alpha: 1),
                   ending: NSColor(srgbRed: 0.06, green: 0.45, blue: 0.40, alpha: 1))!.draw(in: NSRect(x: 0, y: 0, width: 1200, height: 500), angle: -30)
        NSColor.white.withAlphaComponent(0.85).setFill()
        for (x, y, r) in [(260.0, 300.0, 90.0), (560.0, 190.0, 140.0), (900.0, 320.0, 70.0)] {
            NSBezierPath(ovalIn: NSRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])!
    }

    /// The guide as last committed: the sample below, before some edits.
    static let committed = """
    # Notes MD

    A **minimal** editor to write *Markdown* without seeing the syntax. Here is a \
    [link](https://urcalab.com) and some `inline code` inside a long paragraph that \
    should wrap over several lines to show the width of the column.

    ## Lists

    - First item
    - Second item
    1. One
    2. Two

    This paragraph will be removed.

    ### Tasks

    - [x] Done and ~~struck~~
    - [ ] To do
    """

    static let sample = """
    # Notes MD

    A **minimal** editor to write *Markdown* without seeing the syntax. Here is a \
    [link](https://urcalab.com) and some `inline code` inside a long paragraph that \
    should wrap over several lines to show the width of the column.

    ## Lists

    - First item
    - Second item, now with a longer text to check that the hanging indent works well
    \t- A nested item
    1. One
    2. Two

    ### Tasks

    - [x] Done and ~~struck~~
    - [ ] To do

    ![sketch](assets/sketch.png)

    > A quote, with **bold** inside.

    ---

    ```swift
    let greeting = "hello"
    print(greeting)
    ```

    | Column | Other |
    |--------|-------|
    | a      | b     |
    """
}
