import Foundation
import XCTest
@testable import NotesMD
@testable import NotesMDCore

/// The Mac (git on a clone) and the iPhone (the GitHub API) syncing the same repository.
final class GitSyncTests: XCTestCase {
    private var github: FakeGitHub!
    private var root: URL!
    private var mac: URL!

    override func setUpWithError() throws {
        github = try FakeGitHub(files: ["ideas.md": "uno\ndos\ntres\ncuatro\ncinco\n", "README.md": "# Notas\n"])
        root = FileManager.default.temporaryDirectory.appendingPathComponent("notesmd-gitsync-\(UUID().uuidString)").canonical
        mac = root.appendingPathComponent("mac")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FakeGitHub.git(["clone", "-q", github.bare.path, mac.path])
        try FakeGitHub.git(["-C", mac.path, "config", "user.name", "Mac"])
        try FakeGitHub.git(["-C", mac.path, "config", "user.email", "mac@example.com"])
    }

    override func tearDownWithError() throws {
        github.cleanUp()
        try? FileManager.default.removeItem(at: root)
    }

    private func phone() -> RepoSync {
        RepoSync(repository: github.repository, folder: root.appendingPathComponent("iphone"),
                 stateFolder: root.appendingPathComponent("iphone-state"), client: github.client(), deviceName: "iPhone")
    }

    private func write(_ folder: URL, _ path: String, _ text: String) throws {
        let url = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func read(_ folder: URL, _ path: String) -> String? {
        (try? Data(contentsOf: folder.appendingPathComponent(path))).map { String(decoding: $0, as: UTF8.self) }
    }

    func testNothingToDo() async throws {
        let outcome = try await GitSync.sync(mac)
        XCTAssertEqual(outcome, GitSync.Outcome())
        XCTAssertEqual(try github.log(), ["Seed"])
    }

    @MainActor
    func testClosingWithADebouncedChangeCommitsAndPushesIt() async throws {
        try FakeGitHub.git(["-C", mac.path, "config", "commit.gpgSign", "true"])
        try FakeGitHub.git(["-C", mac.path, "config", "gpg.format", "openpgp"])
        try FakeGitHub.git(["-C", mac.path, "config", "gpg.program", "/usr/bin/false"])
        let controller = SyncController()
        controller.appDidBecomeActive()
        await controller.setRepository(mac)
        controller.setEnabled(true)
        defer { UserDefaults.standard.set(
            UserDefaults.standard.stringArray(forKey: "syncedRepositories")?.filter { $0 != mac.path },
            forKey: "syncedRepositories"
        ) }
        try write(mac, "draft.md", "saved just before quitting\n")
        controller.filesChanged()

        await controller.finishSyncing()

        XCTAssertEqual(try github.log(), ["Add draft.md from Mac", "Seed"])
        XCTAssertEqual(try github.file("draft.md"), "saved just before quitting\n")
        XCTAssertEqual(try FakeGitHub.text(["-C", mac.path, "config", "commit.gpgSign"]), "true")
    }

    func testMacToPhoneAndBack() async throws {
        let iphone = phone()
        _ = try await iphone.sync()

        // The Mac writes; the iPhone sees it.
        try write(mac, "ideas.md", "uno\ndos desde la Mac\ntres\ncuatro\ncinco\n")
        try write(mac, "diario/hoy.md", "hoy\n")
        let pushed = try await GitSync.sync(mac)
        XCTAssertTrue(pushed.committed && pushed.pushed)
        XCTAssertEqual(try github.log().first, "Update 2 files from Mac")
        _ = try await iphone.sync()
        XCTAssertEqual(read(iphone.folder, "ideas.md"), "uno\ndos desde la Mac\ntres\ncuatro\ncinco\n")
        XCTAssertEqual(read(iphone.folder, "diario/hoy.md"), "hoy\n")

        // The iPhone writes; the Mac sees it.
        try write(iphone.folder, "diario/hoy.md", "hoy\ndesde el iPhone\n")
        _ = try await iphone.sync()
        let pulled = try await GitSync.sync(mac)
        XCTAssertTrue(pulled.pulled)
        XCTAssertFalse(pulled.pushed)
        XCTAssertEqual(read(mac, "diario/hoy.md"), "hoy\ndesde el iPhone\n")
        XCTAssertEqual(try github.log(), ["Update hoy.md from iPhone", "Update 2 files from Mac", "Seed"])
    }

    func testEditsToDifferentLinesOnBothSidesMerge() async throws {
        let iphone = phone()
        _ = try await iphone.sync()
        try write(iphone.folder, "ideas.md", "UNO\ndos\ntres\ncuatro\ncinco\n")
        _ = try await iphone.sync()
        try write(mac, "ideas.md", "uno\ndos\ntres\ncuatro\nCINCO\n")

        let outcome = try await GitSync.sync(mac)
        XCTAssertTrue(outcome.pulled && outcome.pushed)
        XCTAssertEqual(outcome.conflictCopies, [])
        XCTAssertEqual(read(mac, "ideas.md"), "UNO\ndos\ntres\ncuatro\nCINCO\n")
        XCTAssertEqual(try github.file("ideas.md"), "UNO\ndos\ntres\ncuatro\nCINCO\n")
        XCTAssertEqual(try FakeGitHub.text(["-C", mac.path, "status", "--porcelain"]), "")
    }

    func testEditsToTheSameLinesKeepBothVersions() async throws {
        let iphone = phone()
        _ = try await iphone.sync()
        try write(iphone.folder, "ideas.md", "uno desde el iPhone\ndos\ntres\ncuatro\ncinco\n")
        _ = try await iphone.sync()
        try write(mac, "ideas.md", "uno desde la Mac\ndos\ntres\ncuatro\ncinco\n")

        let outcome = try await GitSync.sync(mac)
        XCTAssertEqual(outcome.conflictCopies, ["ideas (Mac conflict).md"])
        XCTAssertTrue(outcome.pushed)
        XCTAssertEqual(read(mac, "ideas.md"), "uno desde el iPhone\ndos\ntres\ncuatro\ncinco\n", "GitHub's version stays in the note")
        XCTAssertEqual(read(mac, "ideas (Mac conflict).md"), "uno desde la Mac\ndos\ntres\ncuatro\ncinco\n")
        XCTAssertEqual(try github.file("ideas (Mac conflict).md"), "uno desde la Mac\ndos\ntres\ncuatro\ncinco\n")

        // And the iPhone gets both.
        _ = try await iphone.sync()
        XCTAssertEqual(read(iphone.folder, "ideas (Mac conflict).md"), "uno desde la Mac\ndos\ntres\ncuatro\ncinco\n")
        XCTAssertEqual(try FakeGitHub.text(["-C", mac.path, "status", "--porcelain"]), "")
    }

    func testWithoutUpstreamItExplains() async throws {
        let lonely = root.appendingPathComponent("lonely")
        try FakeGitHub.git(["init", "-q", "-b", "main", lonely.path])
        let upstream = await GitSync.upstream(in: lonely)
        XCTAssertNil(upstream)
        do {
            _ = try await GitSync.sync(lonely)
            XCTFail("should fail")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("git push -u"), error.localizedDescription)
        }
    }

    func testCommitMessages() {
        XCTAssertEqual(GitSync.commitMessage(nameStatus: "M\0notas/ideas.md\0"), "Update ideas.md from Mac")
        XCTAssertEqual(GitSync.commitMessage(nameStatus: "A\0nueva.md\0"), "Add nueva.md from Mac")
        XCTAssertEqual(GitSync.commitMessage(nameStatus: "R100\0vieja.md\0nueva.md\0"), "Rename nueva.md from Mac")
        XCTAssertEqual(GitSync.commitMessage(nameStatus: "M\0a.md\0D\0b.md\0"), "Update 2 files from Mac")
    }
}

final class SaveMergeTests: XCTestCase {
    func testNoChangeOnDiskWritesOurs() {
        XCTAssertEqual(SaveMerge.resolve(base: "a\n", ours: "a\nb\n", disk: "a\n"), .write("a\nb\n"))
        XCTAssertEqual(SaveMerge.resolve(base: "a\n", ours: "a\nb\n", disk: nil), .write("a\nb\n"))
    }

    func testChangesOnDiskAreMergedIn() {
        let base = "uno\ndos\ntres\n"
        XCTAssertEqual(SaveMerge.resolve(base: base, ours: "UNO\ndos\ntres\n", disk: "uno\ndos\nTRES\n"), .write("UNO\ndos\nTRES\n"))
    }

    func testClashKeepsBoth() {
        XCTAssertEqual(SaveMerge.resolve(base: "a\n", ours: "b\n", disk: "c\n"), .conflict(ours: "b\n", theirs: "c\n"))
    }

    func testConflictCopyNames() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("notesmd-savemerge-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let note = folder.appendingPathComponent("ideas.md")
        let first = SaveMerge.conflictCopy(of: note, device: "Mac")
        XCTAssertEqual(first.lastPathComponent, "ideas (Mac conflict).md")
        try Data().write(to: first)
        XCTAssertEqual(SaveMerge.conflictCopy(of: note, device: "Mac").lastPathComponent, "ideas (Mac conflict 2).md")
    }
}

/// The Mac editor saving over a file that a sync changed underneath it.
@MainActor
final class EditorMergeTests: XCTestCase {
    func testSavingMergesWhatTheSyncBroughtIn() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("notesmd-editormerge-\(UUID().uuidString)").canonical
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let note = folder.appendingPathComponent("nota.md")
        try Data("uno\ndos\ntres\n".utf8).write(to: note)
        let editor = EditorViewController()
        _ = editor.view
        XCTAssertTrue(editor.open(note))
        let textView = try XCTUnwrap(Self.find(in: editor.view))

        textView.setSelectedRange(NSRange(location: 0, length: 3))
        textView.insertText("UNO", replacementRange: textView.selectedRange())
        try Data("uno\ndos\ntres\ncuatro desde el iPhone\n".utf8).write(to: note)  // a pull, before the autosave
        editor.saveNow()

        XCTAssertEqual(try String(contentsOf: note, encoding: .utf8), "UNO\ndos\ntres\ncuatro desde el iPhone\n")
        XCTAssertEqual(textView.string, "UNO\ndos\ntres\ncuatro desde el iPhone\n", "the editor shows the merge")
    }

    private static func find(in view: NSView) -> MarkdownTextView? {
        if let match = view as? MarkdownTextView { return match }
        for subview in view.subviews { if let found = find(in: subview) { return found } }
        return nil
    }
}
