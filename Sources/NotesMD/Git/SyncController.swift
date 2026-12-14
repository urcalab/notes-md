import Foundation
import NotesMDCore

/// Decides when the open repository syncs with GitHub, when that's turned on for it: right after
/// opening, a few seconds after changes stop, every minute while the app is in front, and on
/// request. Only one sync runs at a time; asking during one queues another.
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
    /// Called after a sync that changed files, or that kept conflict copies.
    var didSync: ((GitSync.Outcome) -> Void)?

    private var hasUpstream = false
    private var running = false
    private var again = false
    private var pending: Task<Void, Never>?
    private var timer: Timer?

    static let changeDelay: Duration = .seconds(5)
    static let pullInterval: TimeInterval = 60
    private static let enabledKey = "syncedRepositories"

    // MARK: Repository

    /// Follows the repository at `root` (nil when the folder isn't in one).
    func setRepository(_ root: URL?) async {
        self.root = root
        pending?.cancel()
        hasUpstream = false
        if let root { hasUpstream = await GitSync.upstream(in: root) != nil }
        guard self.root == root else { return }
        updateStatus()
        if isEnabled { syncSoon(after: .zero) }
        updateTimer()
    }

    var isAvailable: Bool { root != nil && hasUpstream }

    var isEnabled: Bool {
        guard let root, hasUpstream else { return false }
        return Self.enabledRoots.contains(root.path)
    }

    func setEnabled(_ enabled: Bool) {
        guard let root, hasUpstream else { return }
        var roots = Self.enabledRoots
        if enabled { roots.insert(root.path) } else { roots.remove(root.path) }
        UserDefaults.standard.set(roots.sorted(), forKey: Self.enabledKey)
        updateStatus()
        updateTimer()
        if enabled { syncSoon(after: .zero) }
    }

    private static var enabledRoots: Set<String> {
        Set(UserDefaults.standard.stringArray(forKey: enabledKey) ?? [])
    }

    // MARK: When to sync

    /// Files changed: sync once they've been still for a moment.
    func filesChanged() {
        guard isEnabled, !running else { return }
        syncSoon(after: Self.changeDelay)
    }

    func syncNow() {
        guard isEnabled else { return }
        syncSoon(after: .zero)
    }

    /// The app came to the front: catch up, and pull every minute while it stays there.
    func appDidBecomeActive() {
        updateTimer()
        if isEnabled { syncSoon(after: .zero) }
    }

    func appWillResignActive() {
        timer?.invalidate()
        timer = nil
        // Leave nothing behind when switching away.
        if isEnabled { syncSoon(after: .zero) }
    }

    private func updateTimer() {
        timer?.invalidate()
        timer = nil
        guard isEnabled else { return }
        timer = Timer.scheduledTimer(withTimeInterval: Self.pullInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncSoon(after: .zero) }
        }
    }

    private func syncSoon(after delay: Duration) {
        pending?.cancel()
        pending = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            await self?.run()
        }
    }

    // MARK: Running

    private func run() async {
        guard let root, isEnabled else { return }
        if running {
            again = true
            return
        }
        running = true
        status = .syncing
        onStatusChange?()
        willSync?()
        do {
            let outcome = try await GitSync.sync(root)
            status = .synced(Date())
            if outcome.pulled || !outcome.conflictCopies.isEmpty { didSync?(outcome) }
        } catch {
            status = .failed(error.localizedDescription)
        }
        running = false
        guard self.root == root else { return }
        onStatusChange?()
        if again {
            again = false
            syncSoon(after: .zero)
        }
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
