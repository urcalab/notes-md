import Foundation
import NotesMDCore

/// Decides when the open repository syncs with GitHub, when that's turned on for it: right after
/// opening, a few seconds after changes stop, every minute in front, every five minutes in the
/// background, and on request. Only one sync runs at a time; asking during one queues another.
@MainActor
final class SyncController {
    enum Status: Equatable {
        /// Not a repository with an upstream on GitHub, or sync is off for it.
        case unavailable
        case off
        case syncing
        case synced(Date)
        case failed(String)
    }

    private(set) var status: Status = .unavailable
    private(set) var root: URL?
    var onStatusChange: (() -> Void)?
    /// Called before each sync, so the editor writes what it has.
    var willSync: (() -> Void)?
    /// Called after a successful sync of the current repository.
    var didSync: ((GitSync.Outcome) -> Void)?

    private var hasUpstream = false
    private var queuedRoots: [URL] = []
    private var worker: Task<Void, Never>?
    private var pending: Task<Void, Never>?
    private var timer: Timer?
    private var isActive = false

    static let changeDelay: Duration = .seconds(5)
    static let pullInterval: TimeInterval = 60
    static let backgroundInterval: TimeInterval = 5 * 60
    private static let enabledKey = "syncedRepositories"
    private static let disabledKey = "disabledSyncRepositories"

    // MARK: Repository

    /// Follows the repository at `root`.
    func setRepository(_ root: URL) async {
        self.root = root
        hasUpstream = false
        let available = await GitSync.upstream(in: root) != nil
        guard self.root == root else { return }
        hasUpstream = available
        updateStatus()
        if isEnabled { syncSoon(after: .zero) }
        updateTimer()
    }

    /// The editor has already saved. Finish the old folder's sync even after another one opens.
    func leaveRepository() {
        if let root, isEnabled { enqueue(root) }
        pending?.cancel()
        pending = nil
        root = nil
        hasUpstream = false
        updateStatus()
        updateTimer()
    }

    func finishSyncing() async {
        leaveRepository()
        await worker?.value
    }

    var hasSyncToFinish: Bool { isEnabled || worker != nil }

    var isAvailable: Bool { root != nil && hasUpstream }

    var isEnabled: Bool {
        guard let root, hasUpstream else { return false }
        return !Self.disabledRoots.contains(root.path)
    }

    func setEnabled(_ enabled: Bool) {
        guard let root, hasUpstream else { return }
        var disabled = Self.disabledRoots
        if enabled { disabled.remove(root.path) } else { disabled.insert(root.path) }
        UserDefaults.standard.set(disabled.sorted(), forKey: Self.disabledKey)
        if !enabled {
            pending?.cancel()
            pending = nil
            queuedRoots.removeAll { $0 == root }
        }
        updateStatus()
        updateTimer()
        if enabled { syncSoon(after: .zero) }
    }

    private static var disabledRoots: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: disabledKey) ?? [])
    }

    // MARK: When to sync

    /// While editing, sync shortly after changes stop. The background timer picks up other changes.
    func filesChanged() {
        guard isActive, isEnabled else { return }
        syncSoon(after: Self.changeDelay)
    }

    func syncNow() {
        guard isEnabled else { return }
        syncSoon(after: .zero)
    }

    /// The app came to the front: catch up, and pull every minute while it stays there.
    func appDidBecomeActive() {
        isActive = true
        updateTimer()
        if isEnabled { syncSoon(after: .zero) }
    }

    func appWillResignActive() {
        isActive = false
        updateTimer()
        // Leave nothing behind when switching away.
        if isEnabled { syncSoon(after: .zero) }
    }

    private func updateTimer() {
        timer?.invalidate()
        timer = nil
        guard isEnabled else { return }
        let interval = isActive ? Self.pullInterval : Self.backgroundInterval
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncSoon(after: .zero) }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func syncSoon(after delay: Duration) {
        pending?.cancel()
        guard let root, isEnabled else { return }
        pending = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self, self.root == root, self.isEnabled else { return }
            self.pending = nil
            self.enqueue(root)
        }
    }

    // MARK: Running

    private func enqueue(_ root: URL) {
        if !queuedRoots.contains(root) { queuedRoots.append(root) }
        guard worker == nil else { return }
        worker = Task {
            while !queuedRoots.isEmpty {
                await run(queuedRoots.removeFirst())
            }
            worker = nil
        }
    }

    private func run(_ root: URL) async {
        guard !Self.disabledRoots.contains(root.path) else { return }
        if self.root == root {
            status = .syncing
            onStatusChange?()
            willSync?()
        }
        do {
            let outcome = try await GitSync.sync(root)
            guard self.root == root, isEnabled else { return }
            status = .synced(Date())
            didSync?(outcome)
        } catch {
            guard self.root == root, isEnabled else { return }
            status = .failed(error.localizedDescription)
        }
        onStatusChange?()
    }

    private func updateStatus() {
        if !isAvailable {
            status = .unavailable
        } else if !isEnabled {
            status = .off
        } else if case .synced = status {
            // keep the time of the last sync
        } else {
            status = .synced(.distantPast)
        }
        onStatusChange?()
    }

    /// For the status bar: a symbol and a short text.
    var label: (symbol: String, text: String, help: String)? {
        switch status {
        case .unavailable:
            return nil
        case .off:
            return ("icloud.slash", "Sync off", "This folder doesn’t sync with GitHub. Turn it on in File › Sync with GitHub.")
        case .syncing:
            return ("arrow.triangle.2.circlepath", "Syncing…", "Committing, pulling and pushing")
        case .synced(let date):
            let text = date == .distantPast ? "Synced" : "Synced \(Self.relative(date))"
            return ("checkmark.icloud", text, "Click to sync now")
        case .failed(let message):
            return ("exclamationmark.icloud", "Sync failed", message + " Click to try again.")
        }
    }

    static func relative(_ date: Date, now: Date = Date()) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "just now" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: now)
    }
}
