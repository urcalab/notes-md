import Foundation
import NotesMDCore
import Observation
import UIKit

/// The single GitHub repository on this iPhone, its synced Front manifest, and keeping it in
/// step with GitHub automatically.
@MainActor
@Observable
final class AppModel {
    enum SyncStatus: Equatable {
        case idle(lastSynced: Date?)
        case syncing
        case failed(String)
    }

    private(set) var repository: GitHubRepository?
    private(set) var syncStatus: SyncStatus = .idle(lastSynced: nil)
    /// Goes up whenever files or the Front manifest change, so views reload.
    private(set) var revision = 0
    private(set) var hasToken = Keychain.token() != nil
    var paletteID: String {
        didSet {
            UserDefaults.standard.set(paletteID, forKey: Self.paletteKey)
            applyPalette()
        }
    }
    var writingCheckEnabled: Bool {
        didSet {
            WritingSettings.isEnabled = writingCheckEnabled
        }
    }

    private var repoSync: RepoSync?
    private var pendingSync: Task<Void, Never>?
    private var runningSync: Task<Void, Never>?
    private var syncAgain = false
    private var lastSynced: Date?
    private let openEditors = NSHashTable<NoteEditorController>.weakObjects()

    static let saveSyncDelay: Duration = .seconds(4)
    static let pullInterval: Duration = .seconds(60)
    static let themeDidChange = Notification.Name("NotesMDThemeDidChange")
    private static let repositoryKey = "selectedRepository"
    private static let legacyRepositoriesKey = "repositories"
    private static let paletteKey = "theme"

    init() {
        paletteID = UserDefaults.standard.string(forKey: Self.paletteKey) ?? Palette.emerald.id
        writingCheckEnabled = WritingSettings.isEnabled
        if let data = UserDefaults.standard.data(forKey: Self.repositoryKey),
           let saved = try? JSONDecoder().decode(GitHubRepository.self, from: data) {
            repository = saved
        } else if let data = UserDefaults.standard.data(forKey: Self.legacyRepositoriesKey),
                  let legacy = try? JSONDecoder().decode([GitHubRepository].self, from: data),
                  let first = legacy.first {
            // Migrate cleanly from the earlier multi-repo version.
            repository = first
            UserDefaults.standard.set(try? JSONEncoder().encode(first), forKey: Self.repositoryKey)
        }
        #if DEBUG
        if ScreenshotMode.shot != nil {
            repository = ScreenshotMode.repository
            hasToken = true
            screenshotNote = ScreenshotMode.seed(folder(for: ScreenshotMode.repository))
            FrontStore.ensureInitialized(in: folder(for: ScreenshotMode.repository))
            lastSynced = Date()
            syncStatus = .idle(lastSynced: lastSynced)
        }
        #endif
        applyPalette()
    }

    /// In screenshot mode, the note the editor screenshots open.
    private(set) var screenshotNote: URL?

    var deviceName: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }

    var repoFolder: URL? {
        repository.map(folder(for:))
    }

    // MARK: Token

    func setToken(_ token: String?) {
        Keychain.setToken(token?.trimmingCharacters(in: .whitespacesAndNewlines))
        hasToken = Keychain.token() != nil
        repoSync = nil
    }

    /// Checks a token by listing the repositories it can reach.
    func verify(token: String) async throws -> [GitHubRepository] {
        try await GitHubClient(token: token.trimmingCharacters(in: .whitespacesAndNewlines)).repositories()
    }

    func availableRepositories() async throws -> [GitHubRepository] {
        guard let token = Keychain.token() else { throw GitHubError.unauthorized }
        return try await GitHubClient(token: token).repositories()
    }

    // MARK: Repository

    func folder(for repository: GitHubRepository) -> URL {
        URL.documentsDirectory.appendingPathComponent(repository.owner).appendingPathComponent(repository.name)
    }

    private func stateFolder(for repository: GitHubRepository) -> URL {
        URL.applicationSupportDirectory.appendingPathComponent("Sync").appendingPathComponent(repository.owner).appendingPathComponent(repository.name)
    }

    func selectRepository(_ newRepository: GitHubRepository) {
        if repository?.id == newRepository.id { return }
        let previous = repository
        pendingSync?.cancel()
        pendingSync = nil
        syncAgain = false
        repoSync = nil
        lastSynced = nil
        syncStatus = .idle(lastSynced: nil)
        repository = newRepository
        UserDefaults.standard.set(try? JSONEncoder().encode(newRepository), forKey: Self.repositoryKey)
        if let previous {
            let inFlight = runningSync
            Task {
                await inFlight?.value
                guard self.repository?.id != previous.id else { return }
                try? FileManager.default.removeItem(at: folder(for: previous))
                try? FileManager.default.removeItem(at: stateFolder(for: previous))
            }
        }
        revision += 1
        syncSoon(after: .zero)
    }

    func clearRepository() {
        guard let current = repository else { return }
        pendingSync?.cancel()
        pendingSync = nil
        syncAgain = false
        repoSync = nil
        lastSynced = nil
        syncStatus = .idle(lastSynced: nil)
        repository = nil
        UserDefaults.standard.removeObject(forKey: Self.repositoryKey)
        let inFlight = runningSync
        Task {
            await inFlight?.value
            guard self.repository?.id != current.id else { return }
            try? FileManager.default.removeItem(at: folder(for: current))
            try? FileManager.default.removeItem(at: stateFolder(for: current))
        }
        revision += 1
    }

    // MARK: Front

    func frontNotes() -> [NoteSummary] {
        guard let root = repoFolder else { return [] }
        return FrontStore.frontNotes(in: root)
    }

    func defaultFolderURL() -> URL? {
        guard let root = repoFolder else { return nil }
        return FrontStore.defaultFolderURL(in: root)
    }

    func defaultFolderRelativePath() -> String {
        guard let root = repoFolder else { return "" }
        return FrontStore.load(in: root).defaultFolder
    }

    func setDefaultFolder(_ folder: String) {
        guard let root = repoFolder else { return }
        FrontStore.setDefaultFolder(folder, in: root)
        revision += 1
        syncSoon()
    }

    func allRepoFolders() -> [String] {
        guard let root = repoFolder else { return [] }
        return FrontStore.allFolders(in: root)
    }

    func touchFront(_ url: URL) {
        guard let root = repoFolder else { return }
        _ = FrontStore.touch(url, in: root)
        revision += 1
    }

    func renameFront(from oldURL: URL, to newURL: URL) {
        guard let root = repoFolder else { return }
        if !FrontStore.rename(from: oldURL, to: newURL, in: root) {
            _ = FrontStore.touch(newURL, in: root)
        }
        revision += 1
    }

    func toggleFront(relativePath: String) {
        guard let root = repoFolder else { return }
        let manifest = FrontStore.load(in: root)
        if manifest.files.contains(relativePath) {
            FrontStore.remove(relativePath: relativePath, in: root)
        } else {
            FrontStore.add(relativePath: relativePath, in: root)
        }
        revision += 1
        syncSoon()
    }

    func addToFront(relativePath: String) {
        guard let root = repoFolder else { return }
        if FrontStore.add(relativePath: relativePath, in: root) {
            revision += 1
            syncSoon()
        }
    }

    /// Deletes the note from disk and removes it from the Front, then syncs (recoverable via Git history).
    func deleteNote(_ url: URL) {
        guard let root = repoFolder else { return }
        try? FileManager.default.removeItem(at: url)
        FrontStore.remove(url, in: root)
        revision += 1
        syncSoon(after: .seconds(1))
    }

    // MARK: Sync

    func editorDidOpen(_ editor: NoteEditorController) { openEditors.add(editor) }

    func editorDidClose(_ editor: NoteEditorController) { openEditors.remove(editor) }

    /// Syncs on activation, then catches up periodically while the scene stays active.
    func syncWhileActive() async {
        while !Task.isCancelled {
            await sync()
            do { try await Task.sleep(for: Self.pullInterval) } catch { return }
        }
    }

    /// Syncs shortly, so a burst of saves makes one commit.
    func syncSoon(after delay: Duration = AppModel.saveSyncDelay) {
        guard repository != nil else { return }
        pendingSync?.cancel()
        pendingSync = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self else { return }
            self.pendingSync = nil
            await self.sync()
        }
    }

    func sync(backgroundRefresh: Bool = false) async {
        guard !Task.isCancelled, screenshotNote == nil, let repository, hasToken else { return }
        if let worker = runningSync {
            if backgroundRefresh { return }
            syncAgain = true
            await worker.value
            return
        }
        let targetID = repository.id
        let worker = Task {
            await syncOnce(repository, onlyIfLocalChanges: backgroundRefresh)
            while !Task.isCancelled, syncAgain, self.repository?.id == targetID {
                syncAgain = false
                await syncOnce(repository)
            }
            runningSync = nil
            if syncAgain, self.repository?.id == targetID {
                syncAgain = false
                syncSoon(after: .zero)
            }
        }
        runningSync = worker
        if backgroundRefresh {
            await withTaskCancellationHandler {
                await worker.value
            } onCancel: {
                worker.cancel()
            }
        } else {
            await worker.value
        }
    }

    private func syncOnce(_ target: GitHubRepository, onlyIfLocalChanges: Bool = false) async {
        guard repository?.id == target.id, let token = Keychain.token() else { return }
        let previousStatus = syncStatus
        syncStatus = .syncing
        let repoFolder = folder(for: target)
        let sync = repoSync ?? RepoSync(
            repository: target,
            folder: repoFolder,
            stateFolder: stateFolder(for: target),
            client: GitHubClient(token: token),
            deviceName: deviceName
        )
        repoSync = sync
        do {
            let result: SyncResult? = if onlyIfLocalChanges {
                try await sync.syncLocalChanges()
            } else {
                try await sync.sync()
            }
            guard repository?.id == target.id else { return }
            guard let result else {
                syncStatus = previousStatus
                return
            }
            FrontStore.ensureInitialized(in: repoFolder)
            for copy in result.conflicts.values {
                FrontStore.add(relativePath: copy, in: repoFolder)
            }
            let now = Date()
            lastSynced = now
            syncStatus = .idle(lastSynced: now)
            if !result.changedLocally.isEmpty || !result.conflicts.isEmpty || revision == 0 {
                revision += 1
            }
        } catch {
            if repository?.id == target.id {
                syncStatus = Task.isCancelled ? previousStatus : .failed(error.localizedDescription)
            }
        }
    }

    /// Lets syncs finish after the app leaves the screen.
    func syncBeforeSuspending() {
        let application = UIApplication.shared
        let task = BackgroundTask()
        task.id = application.beginBackgroundTask(withName: "Sync notes") {
            MainActor.assumeIsolated { task.end() }
        }
        for editor in openEditors.allObjects { editor.save() }
        pendingSync?.cancel()
        pendingSync = nil
        Task {
            await sync()
            task.end()
        }
    }

    var statusText: String {
        switch syncStatus {
        case .syncing:
            return "Syncing…"
        case .failed(let message):
            return "Not synced: \(message)"
        case .idle(let date):
            guard let date else { return "Not synced yet" }
            if Date().timeIntervalSince(date) < 60 { return "Synced just now" }
            let formatter = RelativeDateTimeFormatter()
            formatter.unitsStyle = .full
            return "Synced \(formatter.localizedString(for: date, relativeTo: Date()))"
        }
    }

    // MARK: Theme

    var palette: Palette { Palette.named(paletteID) }

    private func applyPalette() {
        Theme.palette = palette
        NotificationCenter.default.post(name: Self.themeDidChange, object: nil)
    }
}

/// The time iOS gives to finish syncing after leaving the app.
@MainActor
private final class BackgroundTask {
    var id = UIBackgroundTaskIdentifier.invalid

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
