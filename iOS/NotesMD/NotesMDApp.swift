import NotesMDCore
import SwiftUI

@main
struct NotesMDApp: App {
    @State private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .tint(.accentColor)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: Task { await model.syncAll() }
            case .background: model.syncBeforeSuspending()
            default: break
            }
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
