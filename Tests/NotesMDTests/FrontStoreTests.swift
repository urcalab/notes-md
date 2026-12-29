import Foundation
import XCTest
@testable import NotesMD
@testable import NotesMDCore

final class FrontStoreTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("notesmd-front-\(UUID().uuidString)")
            .canonical
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: root)
    }

    @discardableResult
    private func makeNote(_ relativePath: String, content: String, age: TimeInterval) throws -> URL {
        let url = root.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -age)],
            ofItemAtPath: url.path
        )
        return url.canonical
    }

    func testInitialSeedPicksMostRecentlyUpdatedAndOrdersNewestFirst() throws {
        for i in 1...12 {
            try makeNote("note-\(i).md", content: "# Note \(i)\nBody", age: TimeInterval(i * 60))
        }

        let manifest = FrontStore.ensureInitialized(in: root)
        XCTAssertEqual(manifest.files.count, FrontStore.initialSeedLimit)
        XCTAssertTrue(FileManager.default.fileExists(atPath: FrontStore.manifestURL(in: root).path))

        let notes = FrontStore.frontNotes(in: root)
        XCTAssertEqual(notes.count, 10)
        XCTAssertEqual(notes.first?.title, "Note 1")
        XCTAssertEqual(notes.last?.title, "Note 10")
        XCTAssertFalse(notes.contains(where: { $0.title == "Note 11" }))
    }

    func testTouchAddRemoveRenameAndDefaultFolder() throws {
        let a = try makeNote("a.md", content: "# A\n", age: 300)
        let b = try makeNote("sub/b.md", content: "# B\n", age: 100)
        try FrontStore.save(FrontManifest(files: [], defaultFolder: ""), in: root)

        XCTAssertTrue(FrontStore.frontNotes(in: root).isEmpty)

        XCTAssertTrue(FrontStore.touch(a, in: root))
        XCTAssertFalse(FrontStore.touch(a, in: root))
        XCTAssertEqual(FrontStore.frontNotes(in: root).map(\.title), ["A"])

        XCTAssertTrue(FrontStore.add(relativePath: "sub/b.md", in: root))
        XCTAssertEqual(FrontStore.frontNotes(in: root).map(\.title), ["B", "A"])

        let renamed = root.appendingPathComponent("sub/b-renamed.md").canonical
        try FileManager.default.moveItem(at: b, to: renamed)
        XCTAssertTrue(FrontStore.rename(from: b, to: renamed, in: root))
        XCTAssertEqual(FrontStore.load(in: root).files, ["a.md", "sub/b-renamed.md"])

        FrontStore.setDefaultFolder("sub", in: root)
        XCTAssertEqual(FrontStore.load(in: root).defaultFolder, "sub")
        XCTAssertEqual(FrontStore.defaultFolderURL(in: root).canonical, root.appendingPathComponent("sub").canonical)

        XCTAssertTrue(FrontStore.remove(a, in: root))
        XCTAssertEqual(FrontStore.load(in: root).files, ["sub/b-renamed.md"])
    }

    func testBrowseAndSearchRepository() throws {
        try makeNote("alpha.md", content: "# Alpha\nhello world", age: 120)
        try makeNote("projects/beta.md", content: "# Beta\nsecret keyword", age: 60)
        try FrontStore.save(FrontManifest(files: ["alpha.md"], defaultFolder: ""), in: root)

        let rootItems = FrontStore.browseItems(in: root)
        XCTAssertEqual(rootItems.map(\.name), ["projects", "alpha.md"])
        XCTAssertTrue(rootItems[0].isDirectory)
        XCTAssertTrue(rootItems[1].isInFront)

        let subItems = FrontStore.browseItems(in: root, directory: root.appendingPathComponent("projects"))
        XCTAssertEqual(subItems.map(\.relativePath), ["projects/beta.md"])
        XCTAssertFalse(subItems[0].isInFront)

        let search = FrontStore.searchRepo("keyword", in: root)
        XCTAssertEqual(search.map(\.relativePath), ["projects/beta.md"])
    }

    func testThreeWayMergeCombinesAdditionsAndRemovalsWithoutConflict() throws {
        let base = try FrontStore.encode(FrontManifest(files: ["keep.md", "remove-me.md"], defaultFolder: ""))
        let ours = try FrontStore.encode(FrontManifest(files: ["keep.md", "from-mac.md"], defaultFolder: "notes"))
        let theirs = try FrontStore.encode(FrontManifest(files: ["keep.md", "remove-me.md", "from-iphone.md"], defaultFolder: ""))

        let mergedData = FrontStore.merge(base: base, ours: ours, theirs: theirs)
        let merged = try JSONDecoder().decode(FrontManifest.self, from: mergedData)

        XCTAssertEqual(merged.files, ["from-iphone.md", "from-mac.md", "keep.md"])
        XCTAssertEqual(merged.defaultFolder, "notes")
    }

    func testRepoSyncMergesFrontManifestAcrossTwoDevicesWithoutConflict() async throws {
        let github = try FakeGitHub(files: [
            "shared.md": "# Shared\n",
            "mac.md": "# Mac\n",
            "iphone.md": "# iPhone\n",
            FrontStore.relativePath: String(decoding: try FrontStore.encode(FrontManifest(files: ["shared.md"])), as: UTF8.self),
        ])
        defer { github.cleanUp() }

        let macDir = root.appendingPathComponent("mac")
        let macState = root.appendingPathComponent("mac-state")
        let phoneDir = root.appendingPathComponent("phone")
        let phoneState = root.appendingPathComponent("phone-state")

        let macSync = RepoSync(repository: github.repository, folder: macDir, stateFolder: macState, client: github.client(), deviceName: "Mac")
        let phoneSync = RepoSync(repository: github.repository, folder: phoneDir, stateFolder: phoneState, client: github.client(), deviceName: "iPhone")

        _ = try await macSync.sync()
        _ = try await phoneSync.sync()

        FrontStore.add(relativePath: "mac.md", in: macDir)
        FrontStore.add(relativePath: "iphone.md", in: phoneDir)

        let macResult = try await macSync.sync()
        XCTAssertTrue(macResult.conflicts.isEmpty)

        let phoneResult = try await phoneSync.sync()
        XCTAssertTrue(phoneResult.conflicts.isEmpty, "Front manifest should merge conflict-free: \(phoneResult.conflicts)")

        _ = try await macSync.sync()

        XCTAssertEqual(FrontStore.load(in: macDir).files, ["iphone.md", "mac.md", "shared.md"])
        XCTAssertEqual(FrontStore.load(in: phoneDir).files, ["iphone.md", "mac.md", "shared.md"])
    }
}
