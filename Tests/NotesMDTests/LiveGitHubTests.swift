import Foundation
import XCTest
@testable import NotesMDCore

/// Reads a real repository on GitHub, to check the client against GitHub's actual answers.
/// Only reads: a first sync of an empty folder downloads and never commits. Skipped unless
/// NOTESMD_GITHUB_TOKEN is set:
///
///     NOTESMD_GITHUB_TOKEN=$(gh auth token) swift test --filter LiveGitHubTests
final class LiveGitHubTests: XCTestCase {
    func testDownloadsARealRepository() async throws {
        guard let token = ProcessInfo.processInfo.environment["NOTESMD_GITHUB_TOKEN"], !token.isEmpty else {
            throw XCTSkip("Set NOTESMD_GITHUB_TOKEN to read from GitHub")
        }
        let client = GitHubClient(token: token)
        let repository = try await client.repository(owner: "urcalab", name: "notes-md")
        XCTAssertEqual(repository.defaultBranch, "main")
        let all = try await client.repositories()
        XCTAssertFalse(all.isEmpty)

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("notesmd-live-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let sync = RepoSync(repository: repository, folder: root.appendingPathComponent("files"),
                            stateFolder: root.appendingPathComponent("state"), client: client, deviceName: "Test")
        let result = try await sync.sync()
        XCTAssertNil(result.commit, "a first sync only downloads")
        XCTAssertTrue(result.changedLocally.contains("README.md"))
        let readme = try String(contentsOf: root.appendingPathComponent("files/README.md"), encoding: .utf8)
        XCTAssertTrue(readme.contains("Notes MD"))
        // Binary files come through intact: the icon is a PNG.
        let icon = try Data(contentsOf: root.appendingPathComponent("files/docs/icon.png"))
        XCTAssertEqual(Array(icon.prefix(4)), [0x89, 0x50, 0x4E, 0x47])
        let head = try await client.head(of: repository, branch: "main")
        let lastCommit = await sync.lastCommit
        XCTAssertEqual(lastCommit, head)

        let again = try await sync.sync()
        XCTAssertEqual(again, SyncResult(), "a second sync finds nothing to do")
    }
}
