import AppKit
import XCTest
@testable import NotesMD
@testable import NotesMDCore

final class GitStatusTests: XCTestCase {
    private func parse(_ entries: [String]) -> GitStatus {
        GitStatus.parse(Data(entries.joined(separator: "\0").utf8 + [0]), root: "/repo")
    }

    func testParsesChangesAndFolders() {
        let status = parse([
            "## main...origin/main [ahead 2, behind 1]",
            " M notes/a.md",
            "A  notes/new.md",
            "?? drafts/",
            " D old.md",
            "R  renamed.md", "before.md",
            "UU conflict.md",
        ])
        XCTAssertEqual(status.branch, "main")
        XCTAssertEqual(status.ahead, 2)
        XCTAssertEqual(status.behind, 1)
        XCTAssertEqual(status.change(at: "/repo/notes/a.md"), .modified)
        XCTAssertEqual(status.change(at: "/repo/notes/new.md"), .added)
        XCTAssertEqual(status.change(at: "/repo/drafts/idea.md"), .untracked, "files inside an untracked folder")
        XCTAssertEqual(status.change(at: "/repo/old.md"), .deleted)
        XCTAssertEqual(status.change(at: "/repo/renamed.md"), .renamed)
        XCTAssertNil(status.change(at: "/repo/before.md"), "the original path of a rename isn't a change")
        XCTAssertEqual(status.change(at: "/repo/conflict.md"), .conflicted)
        XCTAssertNil(status.change(at: "/repo/notes/same.md"))
        XCTAssertEqual(status.folderChange(at: "/repo/notes"), .modified, "a folder shows its most significant change")
        XCTAssertEqual(status.folderChange(at: "/repo"), .conflicted)
        XCTAssertNil(status.folderChange(at: "/repo/elsewhere"))
    }

    func testParsesBranchLines() {
        XCTAssertEqual(parse(["## No commits yet on main"]).branch, "main")
        XCTAssertEqual(parse(["## HEAD (no branch)"]).branch, "HEAD")
        XCTAssertEqual(parse(["## feature/x"]).branch, "feature/x")
    }

    func testKeepsNonASCIIPaths() {
        let status = parse(["## main", " M Reunión ñandú.md"])
        XCTAssertEqual(status.change(at: "/repo/Reunión ñandú.md"), .modified)
    }
}

final class LineDiffTests: XCTestCase {
    func testMarkers() {
        let old = "uno\ndos\ntres\ncuatro\ncinco"
        let new = "uno\nDOS\ntres\nnueva\ncuatro"
        let markers = LineDiff.markers(old: old, new: new).markers
        XCTAssertEqual(markers, [
            LineDiff.Marker(lines: 1..<2, kind: .modified),
            LineDiff.Marker(lines: 3..<4, kind: .added),
            LineDiff.Marker(lines: 5..<5, kind: .deleted),
        ])
    }

    func testNewFileIsAllAdded() {
        XCTAssertEqual(LineDiff.markers(old: nil, new: "a\nb").markers, [LineDiff.Marker(lines: 0..<2, kind: .added)])
        XCTAssertEqual(LineDiff.markers(old: "same", new: "same").markers, [])
    }

    func testLineStartsAreUTF16Offsets() {
        let markers = LineDiff.markers(old: "", new: "año 🎉\nb")
        XCTAssertEqual(markers.lineStarts, [0, 7])
    }

    func testHunksKeepContextAndNumbers() {
        let old = (1...20).map { "línea \($0)" }.joined(separator: "\n")
        var lines = (1...20).map { "línea \($0)" }
        lines[9] = "cambiada"
        let hunks = LineDiff.hunks(old: old, new: lines.joined(separator: "\n"), context: 2)
        XCTAssertEqual(hunks.count, 1)
        let kinds = hunks[0].lines.map(\.kind)
        XCTAssertEqual(kinds, [.context, .context, .removed, .added, .context, .context])
        XCTAssertEqual(hunks[0].lines[2].text, "línea 10")
        XCTAssertEqual(hunks[0].lines[2].oldNumber, 10)
        XCTAssertEqual(hunks[0].lines[3].newNumber, 10)
    }

    func testDistantChangesMakeSeparateHunks() {
        let old = (1...30).map(String.init).joined(separator: "\n")
        var lines = (1...30).map(String.init)
        lines[2] = "x"
        lines[25] = "y"
        XCTAssertEqual(LineDiff.hunks(old: old, new: lines.joined(separator: "\n")).count, 2)
    }

    func testDeletedFile() {
        let hunks = LineDiff.hunks(old: "a\nb", new: "")
        XCTAssertEqual(hunks.flatMap(\.lines).map(\.kind), [.removed, .removed])
    }
}

/// Runs against a real repository in a temporary folder, with the git on this Mac.
@MainActor
final class GitRepositoryTests: XCTestCase {
    private var folder: URL!

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("notesmd-git-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("notes"), withIntermediateDirectories: true)
        folder = folder.canonical
        try git("init", "-q", "-b", "main")
        try git("config", "user.email", "test@example.com")
        try git("config", "user.name", "Test")
        try write("notes/a.md", "# A\n\nuno\ndos\n")
        try write("b.md", "b\n")
        try git("add", ".")
        try git("commit", "-q", "-m", "first")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
    }

    @discardableResult
    private func git(_ arguments: String...) throws -> String {
        let process = Process()
        process.executableURL = try XCTUnwrap(Git.executable)
        process.arguments = arguments
        process.currentDirectoryURL = folder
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

    func testStatusAndCommittedText() async throws {
        try write("notes/a.md", "# A\n\nuno\nDOS\n")
        try write("notes/nueva.md", "hola\n")
        try git("mv", "b.md", "c.md")

        let repository = try await XCTUnwrapAsync(await GitRepository.find(for: folder.appendingPathComponent("notes")))
        XCTAssertEqual(repository.root, folder)

        let status = try await repository.status(of: folder)
        XCTAssertEqual(status.branch, "main")
        XCTAssertEqual(status.change(at: folder.appendingPathComponent("notes/a.md").path), .modified)
        XCTAssertEqual(status.change(at: folder.appendingPathComponent("notes/nueva.md").path), .untracked)
        XCTAssertEqual(status.change(at: folder.appendingPathComponent("c.md").path), .renamed)
        XCTAssertNil(status.change(at: folder.appendingPathComponent("b.md").path))

        let committed = await repository.committedText(of: folder.appendingPathComponent("notes/a.md"))
        XCTAssertEqual(committed, "# A\n\nuno\ndos\n")
        let missing = await repository.committedText(of: folder.appendingPathComponent("notes/nueva.md"))
        XCTAssertNil(missing)
    }

    func testStatusOfASubfolderOnlyListsItsFiles() async throws {
        try write("notes/a.md", "cambio\n")
        try write("b.md", "cambio\n")
        let repository = try await XCTUnwrapAsync(await GitRepository.find(for: folder))
        let status = try await repository.status(of: folder.appendingPathComponent("notes"))
        XCTAssertEqual(status.changedPaths, [folder.appendingPathComponent("notes/a.md").path])
    }

    func testMonitorGivesTheBaseOfEachFile() async throws {
        try write("notes/nueva.md", "hola\n")
        let monitor = GitMonitor()
        await monitor.open(folder)
        XCTAssertTrue(monitor.isActive)
        let tracked = await monitor.base(for: folder.appendingPathComponent("notes/a.md"))
        XCTAssertEqual(tracked, .committed("# A\n\nuno\ndos\n"))
        let new = await monitor.base(for: folder.appendingPathComponent("notes/nueva.md"))
        XCTAssertEqual(new, .new)

        try git("add", ".")
        try git("commit", "-q", "-m", "second")
        await monitor.refreshNow()
        let committed = await monitor.base(for: folder.appendingPathComponent("notes/nueva.md"))
        XCTAssertEqual(committed, .committed("hola\n"), "a commit refreshes what files are compared against")
    }

    func testNoRepository() async throws {
        let plain = FileManager.default.temporaryDirectory.appendingPathComponent("notesmd-plain-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: plain, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: plain) }
        let found = await GitRepository.find(for: plain)
        XCTAssertNil(found)
        let monitor = GitMonitor()
        await monitor.open(plain)
        XCTAssertFalse(monitor.isActive)
        let base = await monitor.base(for: plain.appendingPathComponent("x.md"))
        XCTAssertEqual(base, .none)
    }
}

private func XCTUnwrapAsync<T>(_ value: T?, file: StaticString = #filePath, line: UInt = #line) async throws -> T {
    try XCTUnwrap(value, file: file, line: line)
}
