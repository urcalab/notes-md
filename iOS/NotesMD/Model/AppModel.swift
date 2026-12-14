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

    private var syncs: [String: RepoSync] = [:]
    private var pending: [String: Task<Void, Never>] = [:]
    private var running = Set<String>()
    private var again = Set<String>()
    private var lastSynced: [String: Date] = [:]

    static let saveSyncDelay: Duration = .seconds(4)
    static let themeDidChange = Notification.Name("NotesMDThemeDidChange")
    private static let repositoriesKey = "repositories"
    private static let paletteKey = "theme"

    init() {
        paletteID = UserDefaults.standard.string(forKey: Self.paletteKey) ?? Palette.emerald.id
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
        pending[repository.id]?.cancel()
        syncs[repository.id] = nil
        status[repository.id] = nil
        try? FileManager.default.removeItem(at: folder(for: repository))
        try? FileManager.default.removeItem(at: stateFolder(for: repository))
        revision += 1
    }

    func repository(containing url: URL) -> GitHubRepository? {
        repositories.first { url.standardizedFileURL.path.hasPrefix(folder(for: $0).standardizedFileURL.path + "/") }
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(repositories), forKey: Self.repositoriesKey)
    }

    // MARK: Sync

    func syncAll() async {
        await withTaskGroup(of: Void.self) { group in
            for repository in repositories {
                group.addTask { await self.sync(repository) }
            }
        }
    }

    /// Syncs shortly, so a burst of saves makes one commit.
    func syncSoon(_ repository: GitHubRepository, after delay: Duration = AppModel.saveSyncDelay) {
        pending[repository.id]?.cancel()
        pending[repository.id] = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            await self?.sync(repository)
        }
    }

    func sync(_ repository: GitHubRepository) async {
        guard screenshotNote == nil else { return }
        guard repositories.contains(where: { $0.id == repository.id }), let token = Keychain.token() else { return }
        if running.contains(repository.id) {
            again.insert(repository.id)
            return
        }
        running.insert(repository.id)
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
            let result = try await sync.sync()
            lastSynced[repository.id] = Date()
            status[repository.id] = .idle(lastSynced: Date())
            if !result.changedLocally.isEmpty { revision += 1 }
        } catch {
            status[repository.id] = .failed(error.localizedDescription)
        }
        running.remove(repository.id)
        if again.remove(repository.id) != nil { await self.sync(repository) }
    }

    /// Lets syncs finish after the app leaves the screen.
    func syncBeforeSuspending() {
        let application = UIApplication.shared
        let task = BackgroundTask()
        task.id = application.beginBackgroundTask(withName: "Sync notes") {
            MainActor.assumeIsolated { task.end() }
        }
        Task {
            for repository in repositories { pending[repository.id]?.cancel() }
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
