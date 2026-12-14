import Foundation
import NotesMDCore

/// What a file is compared against to show its changes.
enum GitBase: Equatable, Sendable {
    /// Not in a repository, or ignored: nothing to show.
    case none
    /// Not committed yet: every line is new.
    case new
    /// The text in the last commit.
    case committed(String)

    var text: String? {
        if case .committed(let text) = self { return text }
        return nil
    }
}

/// Keeps the Git status of the open folder current. File changes (reported by the folder
/// watcher) and commits made elsewhere trigger a refresh, a moment after they stop.
@MainActor
final class GitMonitor {
    private(set) var repository: GitRepository?
    private(set) var status = GitStatus()
    /// Called after the repository, the status or the last commit change.
    var onChange: (() -> Void)?

    private var folder: URL?
    private var headCommit: String?
    private var committedTexts: [String: String?] = [:]
    private var refreshTask: Task<Void, Never>?
    private var generation = 0

    static let refreshDelay: Duration = .milliseconds(300)

    var isActive: Bool { repository != nil }

    /// Starts following `folder`. Call `refresh` when files change.
    func open(_ folder: URL) async {
        generation += 1
        let current = generation
        self.folder = folder
        repository = nil
        status = GitStatus()
        headCommit = nil
        committedTexts = [:]
        refreshTask?.cancel()
        let repository = await GitRepository.find(for: folder)
        guard current == generation else { return }
        self.repository = repository
        await refreshNow()
    }

    /// The folders to watch for changes: the open folder, plus the repository's git directory
    /// when it lives outside it (so commits made in a terminal are noticed).
    var gitDirectoryOutsideFolder: URL? {
        guard let repository, let folder else { return nil }
        let gitPath = repository.gitDirectory.path
        return gitPath.hasPrefix(folder.path + "/") ? nil : repository.gitDirectory
    }

    /// Refreshes shortly, so a burst of changes leads to one `git status`.
    func refresh() {
        guard repository != nil else { return }
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: Self.refreshDelay)
            guard !Task.isCancelled else { return }
            await self?.refreshNow()
        }
    }

    func refreshNow() async {
        guard let repository, let folder else { return }
        let current = generation
        async let newStatus = try? repository.status(of: folder)
        async let newHead = repository.headCommit()
        let (status, head) = await (newStatus, newHead)
        guard current == generation else { return }
        if head != headCommit {
            headCommit = head
            committedTexts = [:]
        }
        if let status { self.status = status }
        onChange?()
    }

    /// What `file` should be compared against.
    func base(for file: URL) async -> GitBase {
        guard let repository else { return .none }
        let path = file.path
        let change = status.change(at: path)
        if change == .untracked || change == .added { return .new }
        let text: String?
        if let cached = committedTexts[path] {
            text = cached
        } else {
            let current = generation
            text = await repository.committedText(of: file)
            if current == generation { committedTexts[path] = text }
        }
        if let text { return .committed(text) }
        // Not in the last commit and not reported as new: ignored, or outside the repository.
        return change == nil ? .none : .new
    }
}
