import BackgroundTasks
import NotesMDCore
import OSLog
import SwiftUI

@main
struct NotesMDApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase
    private static let refreshID = "cl.urcalab.notesmd.refresh"
    private static let logger = Logger(subsystem: "cl.urcalab.notesmd", category: "BackgroundSync")

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .tint(.accentColor)
                .task(id: scenePhase) {
                    if scenePhase == .active { await model.syncWhileActive() }
                }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                scheduleBackgroundSync()
                model.syncBeforeSuspending()
            }
        }
        .backgroundTask(.appRefresh(Self.refreshID)) {
            await refreshInBackground()
        }
    }

    private func refreshInBackground() async {
        scheduleBackgroundSync()
        await model.syncAll(backgroundRefresh: true)
    }

    private func scheduleBackgroundSync() {
        guard model.screenshotNote == nil, model.hasToken, !model.repositories.isEmpty else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.refreshID)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 5 * 60)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            Self.logger.error("Could not schedule notes sync: \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// Where a navigation goes: a folder of a repository, or a note in it (nil for a new note).
enum Route: Hashable {
    case folder(GitHubRepository, URL)
    case note(GitHubRepository, folder: URL, note: URL?)
}

struct RootView: View {
    #if DEBUG
    private func openScreenshot() {
        guard let shot = ScreenshotMode.shot, let note = model.screenshotNote else { return }
        let repository = ScreenshotMode.repository
        let folder = model.folder(for: repository)
        switch shot {
        case "notes": path = [.folder(repository, folder)]
        case "editor", "editing": path = [.folder(repository, folder), .note(repository, folder: folder, note: note)]
        case "settings": showsSettings = true
        default: break
        }
    }
    #endif

    @Environment(AppModel.self) private var model
    @State private var path: [Route] = []
    @State private var showsSettings = false

    var body: some View {
        NavigationStack(path: $path) {
            FoldersView(showsSettings: $showsSettings)
                .navigationDestination(for: Route.self) { route in
                    switch route {
                    case .folder(let repository, let folder):
                        NotesListView(repository: repository, folder: folder)
                    case .note(let repository, let folder, let note):
                        NoteEditorView(repository: repository, folder: folder, note: note)
                    }
                }
        }
        .sheet(isPresented: $showsSettings) {
            SettingsView()
        }
        .onAppear {
            if !model.hasToken { showsSettings = true }
            #if DEBUG
            openScreenshot()
            #endif
        }
    }
}
