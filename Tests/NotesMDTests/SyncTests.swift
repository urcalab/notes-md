import Foundation
import XCTest
@testable import NotesMD
@testable import NotesMDCore

final class Merge3Tests: XCTestCase {
    func testChangesOnBothSidesInDifferentPlacesMerge() {
        let base = "uno\ndos\ntres\ncuatro\ncinco\n"
        let ours = "UNO\ndos\ntres\ncuatro\ncinco\n"
        let theirs = "uno\ndos\ntres\ncuatro\nCINCO\nseis\n"
        XCTAssertEqual(Merge3.merge(base: base, ours: ours, theirs: theirs), "UNO\ndos\ntres\ncuatro\nCINCO\nseis\n")
    }

    func testTheSameChangeOnBothSidesIsFine() {
        XCTAssertEqual(Merge3.merge(base: "a\nb\n", ours: "a\nB\n", theirs: "a\nB\n"), "a\nB\n")
    }

    func testDifferentChangesToTheSameLinesConflict() {
        XCTAssertNil(Merge3.merge(base: "a\nb\nc\n", ours: "a\nX\nc\n", theirs: "a\nY\nc\n"))
    }

    func testInsertionsAtTheSamePlaceConflict() {
        XCTAssertNil(Merge3.merge(base: "a\nb\n", ours: "a\nmío\nb\n", theirs: "a\nsuyo\nb\n"))
    }

    func testOneSideUnchanged() {
        XCTAssertEqual(Merge3.merge(base: "a", ours: "a", theirs: "b"), "b")
        XCTAssertEqual(Merge3.merge(base: "a", ours: "b", theirs: "a"), "b")
    }

    func testDeletionAndEditFarApart() {
        let base = "1\n2\n3\n4\n5\n6\n"
        XCTAssertEqual(Merge3.merge(base: base, ours: "1\n3\n4\n5\n6\n", theirs: "1\n2\n3\n4\n5\nseis\n"), "1\n3\n4\n5\nseis\n")
    }

    func testGitBlobSHAMatchesGit() throws {
        // `printf 'hola\n' | git hash-object --stdin`
        XCTAssertEqual(GitBlob.sha(of: Data("hola\n".utf8)), "5c1b14949828006ed75a3e8858957f86a2f7e2eb")
        XCTAssertEqual(GitBlob.sha(of: Data()), "e69de29bb2d1d6434b8b29ae775ad8c2e48c5391")
    }

    func testGitBlobSHAMatchesGitInSHA256Repositories() throws {
        // `printf 'hola\n' | git hash-object --stdin` inside `git init --object-format=sha256`
        XCTAssertEqual(GitBlob.sha(of: Data("hola\n".utf8), format: .sha256), "7c4ec9179e2685a37ce07d3a97887c984018b6e3d8662451fc662db52b4df1b1")
        XCTAssertEqual(GitBlob.Format(sha: String(repeating: "a", count: 64)), .sha256)
        XCTAssertEqual(GitBlob.Format(sha: String(repeating: "a", count: 40)), .sha1)
    }
}

/// The same tests against a repository that names its objects with SHA-256.
final class RepoSyncSHA256Tests: RepoSyncTests {
    override var objectFormat: String { "sha256" }
}

class RepoSyncTests: XCTestCase {
    var objectFormat: String { "sha1" }
    private var github: FakeGitHub!
    private var root: URL!

    override func setUpWithError() throws {
        github = try FakeGitHub(files: [
            "README.md": "# Notas\n",
            "ideas.md": "uno\ndos\ntres\ncuatro\ncinco\n",
            "diario/lunes.md": "lunes\n",
            ".github/config.yml": "x: 1\n",
        ], objectFormat: objectFormat)
        root = FileManager.default.temporaryDirectory.appendingPathComponent("notesmd-sync-\(UUID().uuidString)").canonical
    }

    override func tearDownWithError() throws {
        github.cleanUp()
        try? FileManager.default.removeItem(at: root)
    }

    private func makeSync(_ device: String = "iPhone") -> RepoSync {
        RepoSync(
            repository: github.repository,
            folder: root.appendingPathComponent(device),
            stateFolder: root.appendingPathComponent("\(device)-state"),
            client: github.client(),
            deviceName: device
        )
    }

    private func local(_ sync: RepoSync, _ path: String) async -> String? {
        let url = sync.folder.appendingPathComponent(path)
        return (try? Data(contentsOf: url)).map { String(decoding: $0, as: UTF8.self) }
    }

    private func write(_ sync: RepoSync, _ path: String, _ text: String) throws {
        let url = sync.folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func testFirstSyncDownloadsEverythingButHiddenFiles() async throws {
        let sync = makeSync()
        let result = try await sync.sync()
        XCTAssertNil(result.commit)
        XCTAssertEqual(result.changedLocally, ["README.md", "ideas.md", "diario/lunes.md"])
        let lunes = await local(sync, "diario/lunes.md")
        XCTAssertEqual(lunes, "lunes\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: sync.folder.appendingPathComponent(".github").path))

        let again = try await sync.sync()
        XCTAssertEqual(again, SyncResult(), "nothing changed, nothing to do")
        XCTAssertEqual(try github.log(), ["Seed"])
    }

    func testLocalEditsBecomeOneCommit() async throws {
        let sync = makeSync()
        _ = try await sync.sync()
        try write(sync, "ideas.md", "uno\nDOS\ntres\ncuatro\ncinco\n")
        try write(sync, "nuevas/hoy.md", "hoy\n")
        try FileManager.default.removeItem(at: sync.folder.appendingPathComponent("README.md"))

        let result = try await sync.sync()
        XCTAssertNotNil(result.commit)
        XCTAssertEqual(result.uploaded, ["ideas.md", "nuevas/hoy.md", "README.md"])
        XCTAssertEqual(try github.file("ideas.md"), "uno\nDOS\ntres\ncuatro\ncinco\n")
        XCTAssertEqual(try github.file("nuevas/hoy.md"), "hoy\n")
        XCTAssertNil(try github.file("README.md"))
        XCTAssertEqual(try github.log(), ["Update 3 files from iPhone", "Seed"])
        XCTAssertEqual(try github.file(".github/config.yml"), "x: 1\n", "files the app doesn't sync are kept")
    }

    func testBackgroundSyncUploadsOnlyWhenThereAreLocalChanges() async throws {
        let sync = makeSync()
        _ = try await sync.sync()
        let previousRequestCount = github.requests.count

        let idle = try await sync.syncLocalChanges()
        XCTAssertNil(idle)
        XCTAssertEqual(github.requests.count, previousRequestCount)

        try write(sync, "draft.md", "background edit\n")
        let changed = try await sync.syncLocalChanges()
        XCTAssertNotNil(changed?.commit)
        XCTAssertEqual(try github.file("draft.md"), "background edit\n")

        let sent = try await sync.syncLocalChanges()
        XCTAssertNil(sent)
        XCTAssertEqual(try github.log(), ["Add draft.md from iPhone", "Seed"])
    }

    func testChangesFromElsewhereComeDown() async throws {
        let sync = makeSync()
        _ = try await sync.sync()
        try github.commitElsewhere(["ideas.md": "cambiado en la Mac\n", "diario/lunes.md": nil, "fotos/a.md": "a\n"])
        let result = try await sync.sync()
        XCTAssertNil(result.commit)
        XCTAssertEqual(result.changedLocally, ["ideas.md", "diario/lunes.md", "fotos/a.md"])
        let ideas = await local(sync, "ideas.md")
        XCTAssertEqual(ideas, "cambiado en la Mac\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: sync.folder.appendingPathComponent("diario").path), "empty folders go away")
    }

    func testEditsOnBothSidesMerge() async throws {
        let sync = makeSync()
        _ = try await sync.sync()
        try write(sync, "ideas.md", "UNO\ndos\ntres\ncuatro\ncinco\n")
        try github.commitElsewhere(["ideas.md": "uno\ndos\ntres\ncuatro\nCINCO\n"])

        let result = try await sync.sync()
        XCTAssertEqual(result.conflicts, [:])
        let merged = "UNO\ndos\ntres\ncuatro\nCINCO\n"
        XCTAssertEqual(try github.file("ideas.md"), merged)
        let ideas = await local(sync, "ideas.md")
        XCTAssertEqual(ideas, merged)

        // The merged text is the new base: the next edit merges from it.
        try github.commitElsewhere(["ideas.md": "UNO\ndos\nTRES\ncuatro\nCINCO\n"])
        try write(sync, "ideas.md", "UNO\ndos\ntres\ncuatro\nCINCO\nseis\n")
        _ = try await sync.sync()
        XCTAssertEqual(try github.file("ideas.md"), "UNO\ndos\nTRES\ncuatro\nCINCO\nseis\n")
    }

    func testEditsToTheSameLinesKeepBothVersions() async throws {
        let sync = makeSync()
        _ = try await sync.sync()
        try write(sync, "ideas.md", "uno desde el iPhone\ndos\ntres\ncuatro\ncinco\n")
        try github.commitElsewhere(["ideas.md": "uno desde la Mac\ndos\ntres\ncuatro\ncinco\n"])

        let result = try await sync.sync()
        XCTAssertEqual(result.conflicts, ["ideas.md": "ideas (iPhone conflict).md"])
        XCTAssertEqual(try github.file("ideas.md"), "uno desde la Mac\ndos\ntres\ncuatro\ncinco\n")
        XCTAssertEqual(try github.file("ideas (iPhone conflict).md"), "uno desde el iPhone\ndos\ntres\ncuatro\ncinco\n")
        let mine = await local(sync, "ideas (iPhone conflict).md")
        let theirs = await local(sync, "ideas.md")
        XCTAssertEqual(mine, "uno desde el iPhone\ndos\ntres\ncuatro\ncinco\n")
        XCTAssertEqual(theirs, "uno desde la Mac\ndos\ntres\ncuatro\ncinco\n")
    }

    func testNothingIsSentWhenOnlyGitHubChanged() async throws {
        let sync = makeSync()
        _ = try await sync.sync()
        try github.commitElsewhere(["ideas.md": "todo\nnuevo\n", "README.md": nil])

        let result = try await sync.sync()
        XCTAssertNil(result.commit, "untouched notes aren't uploaded")
        XCTAssertEqual(result.conflicts, [:])
        XCTAssertNil(try github.file("README.md"), "a note deleted elsewhere doesn't come back")
        XCTAssertEqual(try github.log(), ["Elsewhere", "Seed"])
        let ideas = await local(sync, "ideas.md")
        XCTAssertEqual(ideas, "todo\nnuevo\n")
        let idle = try await sync.syncLocalChanges()
        XCTAssertNil(idle, "the folder matches the last sync")
    }

    func testAConflictCopyNeverReplacesOneOnGitHub() async throws {
        let sync = makeSync()
        _ = try await sync.sync()
        try write(sync, "ideas.md", "uno desde el iPhone\ndos\ntres\ncuatro\ncinco\n")
        try github.commitElsewhere([
            "ideas.md": "uno desde la Mac\ndos\ntres\ncuatro\ncinco\n",
            "ideas (iPhone conflict).md": "otra copia, con algo que no está en otro lado\n",
        ])

        let result = try await sync.sync()
        XCTAssertEqual(result.conflicts, ["ideas.md": "ideas (iPhone conflict 2).md"])
        XCTAssertEqual(try github.file("ideas (iPhone conflict).md"), "otra copia, con algo que no está en otro lado\n")
        XCTAssertEqual(try github.file("ideas (iPhone conflict 2).md"), "uno desde el iPhone\ndos\ntres\ncuatro\ncinco\n")
    }

    func testASyncCutShortWhileDownloadingPicksUpWhereItLeft() async throws {
        let sync = makeSync()
        _ = try await sync.sync()
        let mine = "uno desde el iPhone\ndos\ntres\ncuatro\ncinco\n"
        try write(sync, "ideas.md", mine)
        try github.commitElsewhere([
            "ideas.md": "uno desde la Mac\ndos\ntres\ncuatro\ncinco\n",
            "README.md": "# Notas dos\n", "diario/lunes.md": "lunes dos\n",
        ])
        // The merge reads one blob; then one download works and iOS cuts the rest.
        github.blobDownloadsLeft = 2
        do {
            _ = try await sync.sync()
            XCTFail("should be cut short")
        } catch {}
        github.blobDownloadsLeft = nil
        XCTAssertEqual(try github.file("ideas (iPhone conflict).md"), mine)

        // Meanwhile the notes move on, on the same lines. A new process starts from what's on disk.
        try github.commitElsewhere([
            "ideas.md": "uno otra vez\ndos\ntres\ncuatro\ncinco\n",
            "README.md": "# Notas tres\n", "diario/lunes.md": "lunes tres\n",
        ])
        let next = try await makeSync().sync()
        XCTAssertNil(next.commit, "nothing changed here since")
        XCTAssertEqual(next.conflicts, [:])
        XCTAssertEqual(try github.paths().filter { $0.contains("conflict") }, ["ideas (iPhone conflict).md"])
        for (path, text) in ["ideas.md": "uno otra vez\ndos\ntres\ncuatro\ncinco\n", "README.md": "# Notas tres\n",
                             "diario/lunes.md": "lunes tres\n", "ideas (iPhone conflict).md": mine] {
            let onPhone = await local(sync, path)
            XCTAssertEqual(onPhone, text, path)
        }
    }

    func testMergesWithTheBaseFromGitHubWhenItsCopyIsMissing() async throws {
        let sync = makeSync()
        _ = try await sync.sync()
        try FileManager.default.removeItem(at: root.appendingPathComponent("iPhone-state/bases"))
        try write(sync, "ideas.md", "UNO\ndos\ntres\ncuatro\ncinco\n")
        try github.commitElsewhere(["ideas.md": "uno\ndos\ntres\ncuatro\nCINCO\n"])

        let result = try await makeSync().sync()
        XCTAssertEqual(result.conflicts, [:])
        XCTAssertEqual(try github.file("ideas.md"), "UNO\ndos\ntres\ncuatro\nCINCO\n")
    }

    func testDeletedHereButChangedThereIsKept() async throws {
        let sync = makeSync()
        _ = try await sync.sync()
        try FileManager.default.removeItem(at: sync.folder.appendingPathComponent("ideas.md"))
        try github.commitElsewhere(["ideas.md": "lo cambié en la Mac\n"])
        _ = try await sync.sync()
        let ideas = await local(sync, "ideas.md")
        XCTAssertEqual(ideas, "lo cambié en la Mac\n")
        XCTAssertEqual(try github.file("ideas.md"), "lo cambié en la Mac\n")
    }

    func testAPushThatLandsMeanwhileIsRetried() async throws {
        let sync = makeSync()
        _ = try await sync.sync()
        try write(sync, "ideas.md", "UNO\ndos\ntres\ncuatro\ncinco\n")
        github.beforeNextRefUpdate = { [github] in
            try? github!.commitElsewhere(["diario/martes.md": "martes\n"], message: "Meanwhile")
        }
        let result = try await sync.sync()
        XCTAssertNotNil(result.commit)
        XCTAssertEqual(try github.log(), ["Update ideas.md from iPhone", "Meanwhile", "Seed"])
        let martes = await local(sync, "diario/martes.md")
        XCTAssertEqual(martes, "martes\n")
    }

    func testImagesRoundTrip() async throws {
        let sync = makeSync()
        _ = try await sync.sync()
        var bytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        bytes.append(Data((0..<5000).map { UInt8($0 % 251) }))
        let image = sync.folder.appendingPathComponent("assets/foto.png")
        try FileManager.default.createDirectory(at: image.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: image)
        _ = try await sync.sync()

        let other = makeSync("iPad")
        _ = try await other.sync()
        XCTAssertEqual(try Data(contentsOf: other.folder.appendingPathComponent("assets/foto.png")), bytes)
    }

    func testTwoDevicesStayInStep() async throws {
        let phone = makeSync("iPhone"), pad = makeSync("iPad")
        _ = try await phone.sync()
        _ = try await pad.sync()
        try write(phone, "diario/lunes.md", "lunes\nescrito en el iPhone\n")
        _ = try await phone.sync()
        try write(pad, "ideas.md", "uno\ndos\ntres\ncuatro\ncinco\nseis desde el iPad\n")
        _ = try await pad.sync()
        _ = try await phone.sync()
        let phoneIdeas = await local(phone, "ideas.md")
        let padLunes = await local(pad, "diario/lunes.md")
        XCTAssertEqual(phoneIdeas, "uno\ndos\ntres\ncuatro\ncinco\nseis desde el iPad\n")
        XCTAssertEqual(padLunes, "lunes\nescrito en el iPhone\n")
    }

    func testAnEditDuringDownloadIsKeptForTheNextSync() async throws {
        let phone = makeSync()
        _ = try await phone.sync()
        try github.commitElsewhere(["ideas.md": "uno\ndos\ntres\ncuatro\nCINCO\n"])
        let note = phone.folder.appendingPathComponent("ideas.md")
        let localEdit = "UNO\ndos\ntres\ncuatro\ncinco\n"
        github.beforeNextBlobDownload = { try Data(localEdit.utf8).write(to: note, options: .atomic) }

        let download = try await phone.sync()

        XCTAssertFalse(download.changedLocally.contains("ideas.md"))
        XCTAssertEqual(try String(contentsOf: note, encoding: .utf8), localEdit)
        let merged = try await phone.sync()
        XCTAssertNotNil(merged.commit)
        XCTAssertEqual(try github.file("ideas.md"), "UNO\ndos\ntres\ncuatro\nCINCO\n")
    }

    func testBadTokenIsReported() async throws {
        var client = github.client()
        client.token = "wrong"
        let sync = RepoSync(repository: github.repository, folder: root.appendingPathComponent("x"),
                            stateFolder: root.appendingPathComponent("x-state"), client: client, deviceName: "iPhone")
        do {
            _ = try await sync.sync()
            XCTFail("should fail")
        } catch {
            XCTAssertEqual(error as? GitHubError, .unauthorized)
        }
    }
}

final class NoteIndexTests: XCTestCase {
    func testTitleAndPreview() {
        XCTAssertEqual(NoteIndex.titleAndPreview(of: "# Viaje a **Chiloé**\n\n- [ ] comprar [pasajes](https://x)\n").title, "Viaje a Chiloé")
        XCTAssertEqual(NoteIndex.titleAndPreview(of: "# Viaje\n\n- [ ] comprar [pasajes](https://x)\n").preview, "comprar pasajes")
        XCTAssertEqual(NoteIndex.titleAndPreview(of: "---\ntitle: x\n---\n\nHola\nmundo").title, "Hola")
        XCTAssertEqual(NoteIndex.titleAndPreview(of: "\n\n").title, "")
        XCTAssertEqual(NoteIndex.titleAndPreview(of: "# Libros\n1. *El infinito en un junco*\n").preview, "El infinito en un junco")
        XCTAssertEqual(NoteIndex.plain("mi_variable_larga"), "mi_variable_larga")
    }

    func testFileNames() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("notesmd-index-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertEqual(NoteIndex.fileName(forTitle: "# Ideas: viaje/2027?", in: folder).lastPathComponent, "Ideas viaje2027.md")
        XCTAssertEqual(NoteIndex.fileName(forTitle: "", in: folder).lastPathComponent, "Untitled.md")
        try Data().write(to: folder.appendingPathComponent("Compras.md"))
        XCTAssertEqual(NoteIndex.fileName(forTitle: "Compras", in: folder).lastPathComponent, "Compras 2.md")
        XCTAssertEqual(NoteIndex.fileName(forTitle: "Compras", in: folder, keeping: folder.appendingPathComponent("Compras.md")).lastPathComponent, "Compras.md")
        let long = NoteIndex.fileName(forTitle: String(repeating: "palabra ", count: 20), in: folder).lastPathComponent
        XCTAssertLessThanOrEqual(long.count, 63)
    }

    func testContentsAndSearch() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("notesmd-index-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(at: folder.appendingPathComponent("Viajes"), withIntermediateDirectories: true)
        try fm.createDirectory(at: folder.appendingPathComponent("assets"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        try Data("# Antigua\n".utf8).write(to: folder.appendingPathComponent("a.md"))
        try Data("# Nueva\nCanción".utf8).write(to: folder.appendingPathComponent("b.md"))
        try Data("# Chiloé\n".utf8).write(to: folder.appendingPathComponent("Viajes/chiloe.md"))
        try Data([0x89]).write(to: folder.appendingPathComponent("assets/x.png"))
        try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)], ofItemAtPath: folder.appendingPathComponent("a.md").path)

        let contents = NoteIndex.contents(of: folder)
        XCTAssertEqual(contents.folders.map(\.lastPathComponent), ["Viajes"], "folders without notes are left out")
        XCTAssertEqual(contents.notes.map(\.title), ["Nueva", "Antigua"], "newest first")
        XCTAssertEqual(NoteIndex.noteCount(in: folder), 3)
        XCTAssertEqual(NoteIndex.search("cancion", in: folder).map(\.title), ["Nueva"], "ignores accents")
        XCTAssertEqual(NoteIndex.search("CHILOE", in: folder).map(\.title), ["Chiloé"])
    }
}
