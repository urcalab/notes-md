import Foundation
import NotesMDCore
import Observation
import UIKit

/// The repositories on this iPhone, and keeping each in step with GitHub.
///
/// Each repository's files live in the app's Documents folder (so they also show in the Files
/// app), under `owner/name`. A sync runs when the app opens or comes back, a few seconds after a
/// note is saved, on pull to refresh, and when leaving the app.
@MainActor
@Observable
final class AppModel {
    enum SyncStatus: Equatable {
        case idle(lastSynced: Date?)
        case syncing
        case failed(String)
    }

    private(set) var repositories: [GitHubRepository] = []
    private(set) var status: [String: SyncStatus] = [:]
    /// Goes up whenever files changed underneath the views (a sync brought changes), so they reload.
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

    private var syncs: [String: RepoSync] = [:]
    private var pending: [String: Task<Void, Never>] = [:]
    private var running: [String: Task<Void, Never>] = [:]
    private var again = Set<String>()
    private var lastSynced: [String: Date] = [:]
    private let openEditors = NSHashTable<NoteEditorController>.weakObjects()

    static let saveSyncDelay: Duration = .seconds(4)
    static let pullInterval: Duration = .seconds(60)
    static let themeDidChange = Notification.Name("NotesMDThemeDidChange")
    private static let repositoriesKey = "repositories"
    private static let paletteKey = "theme"

    init() {
        paletteID = UserDefaults.standard.string(forKey: Self.paletteKey) ?? Palette.emerald.id
        writingCheckEnabled = WritingSettings.isEnabled
        if let data = UserDefaults.standard.data(forKey: Self.repositoriesKey),
           let saved = try? JSONDecoder().decode([GitHubRepository].self, from: data) {
            repositories = saved
        }
        #if DEBUG
        if ScreenshotMode.shot != nil {
            repositories = [ScreenshotMode.repository]
            hasToken = true
            screenshotNote = ScreenshotMode.seed(folder(for: ScreenshotMode.repository))
            lastSynced[ScreenshotMode.repository.id] = Date()
        }
        #endif
        applyPalette()
    }

    /// In screenshot mode, the note the editor screenshots open.
    private(set) var screenshotNote: URL?

    var deviceName: String { UIDevice.current.userInterfaceIdiom == .pad ? "iPad" : "iPhone" }

    // MARK: Token

    func setToken(_ token: String?) {
        Keychain.setToken(token?.trimmingCharacters(in: .whitespacesAndNewlines))
        hasToken = Keychain.token() != nil
        syncs = [:]
    }

    /// Checks a token by listing the repositories it can reach.
    func verify(token: String) async throws -> [GitHubRepository] {
        try await GitHubClient(token: token.trimmingCharacters(in: .whitespacesAndNewlines)).repositories()
    }

    func availableRepositories() async throws -> [GitHubRepository] {
        guard let token = Keychain.token() else { throw GitHubError.unauthorized }
        return try await GitHubClient(token: token).repositories()
    }

    // MARK: Repositories

    func folder(for repository: GitHubRepository) -> URL {
        URL.documentsDirectory.appendingPathComponent(repository.owner).appendingPathComponent(repository.name)
    }

    private func stateFolder(for repository: GitHubRepository) -> URL {
        URL.applicationSupportDirectory.appendingPathComponent("Sync").appendingPathComponent(repository.owner).appendingPathComponent(repository.name)
    }

    func add(_ repository: GitHubRepository) {
        guard !repositories.contains(where: { $0.id == repository.id }) else { return }
        repositories.append(repository)
        repositories.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        save()
        syncSoon(repository, after: .zero)
    }

    /// Takes a repository off this iPhone. GitHub keeps everything.
    func remove(_ repository: GitHubRepository) {
        repositories.removeAll { $0.id == repository.id }
        save()
        pending.removeValue(forKey: repository.id)?.cancel()
        again.remove(repository.id)
        syncs[repository.id] = nil
        status[repository.id] = nil
        lastSynced[repository.id] = nil
        let inFlight = running[repository.id]
        Task {
            await inFlight?.value
            guard !contains(repository) else { return }
            try? FileManager.default.removeItem(at: folder(for: repository))
            try? FileManager.default.removeItem(at: stateFolder(for: repository))
        }
        revision += 1
    }

    func repository(containing url: URL) -> GitHubRepository? {
        repositories.first { url.standardizedFileURL.path.hasPrefix(folder(for: $0).standardizedFileURL.path + "/") }
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(repositories), forKey: Self.repositoriesKey)
    }

    // MARK: Sync

    func editorDidOpen(_ editor: NoteEditorController) { openEditors.add(editor) }

    func editorDidClose(_ editor: NoteEditorController) { openEditors.remove(editor) }

    private func contains(_ repository: GitHubRepository) -> Bool {
        repositories.contains { $0.id == repository.id }
    }

    /// Syncs on activation, then catches up periodically while the scene stays active.
    func syncWhileActive() async {
        while !Task.isCancelled {
            await syncAll()
            do { try await Task.sleep(for: Self.pullInterval) } catch { return }
        }
    }

    func syncAll(backgroundRefresh: Bool = false) async {
        await withTaskGroup(of: Void.self) { group in
            for repository in repositories {
                group.addTask { await self.sync(repository, backgroundRefresh: backgroundRefresh) }
            }
        }
    }

    /// Syncs shortly, so a burst of saves makes one commit.
    func syncSoon(_ repository: GitHubRepository, after delay: Duration = AppModel.saveSyncDelay) {
        guard contains(repository) else { return }
        pending[repository.id]?.cancel()
        pending[repository.id] = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self else { return }
            self.pending[repository.id] = nil
            await self.sync(repository)
        }
    }

    func sync(_ repository: GitHubRepository, backgroundRefresh: Bool = false) async {
        guard !Task.isCancelled, screenshotNote == nil, contains(repository), hasToken else { return }
        if let worker = running[repository.id] {
            if backgroundRefresh { return }
            again.insert(repository.id)
            await worker.value
            return
        }
        let worker = Task {
            await syncOnce(repository, onlyIfLocalChanges: backgroundRefresh)
            while !Task.isCancelled, again.remove(repository.id) != nil {
                await syncOnce(repository)
            }
            running[repository.id] = nil
            if again.remove(repository.id) != nil { syncSoon(repository, after: .zero) }
        }
        running[repository.id] = worker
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

    private func syncOnce(_ repository: GitHubRepository, onlyIfLocalChanges: Bool = false) async {
        guard contains(repository), let token = Keychain.token() else { return }
        let previousStatus = status[repository.id]
        status[repository.id] = .syncing
        let sync = syncs[repository.id] ?? RepoSync(
            repository: repository,
            folder: folder(for: repository),
            stateFolder: stateFolder(for: repository),
            client: GitHubClient(token: token),
            deviceName: deviceName
        )
        syncs[repository.id] = sync
        do {
            let result: SyncResult? = if onlyIfLocalChanges {
                try await sync.syncLocalChanges()
            } else {
                try await sync.sync()
            }
            guard contains(repository) else { return }
            guard let result else {
                status[repository.id] = previousStatus
                return
            }
            let now = Date()
            lastSynced[repository.id] = now
            status[repository.id] = .idle(lastSynced: now)
            if !result.changedLocally.isEmpty { revision += 1 }
        } catch {
            if contains(repository) {
                status[repository.id] = Task.isCancelled ? previousStatus : .failed(error.localizedDescription)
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
        for scheduled in pending.values { scheduled.cancel() }
        pending.removeAll()
        Task {
            await syncAll()
            task.end()
        }
    }

    func statusText(for repository: GitHubRepository) -> String {
        switch status[repository.id] ?? .idle(lastSynced: lastSynced[repository.id]) {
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
