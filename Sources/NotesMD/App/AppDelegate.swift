import AppKit
import NotesMDCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private var windowController: MainWindowController?
    /// Files or folders sent by Finder before the window existed.
    private var pendingURLs: [URL] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.migrateSettings()
        ThemeSettings.apply()
        NSApp.mainMenu = MainMenu.build()
        let windowController = MainWindowController()
        self.windowController = windowController
        windowController.showWindow(nil)

        if let url = pendingURLs.last ?? Self.urlFromArguments() {
            open(url)
        } else {
            _ = windowController.restoreLastFolder()
        }
        pendingURLs = []
        NSApp.activate()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard windowController != nil else {
            pendingURLs.append(contentsOf: urls)
            return
        }
        if let url = urls.last { open(url) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let windowController else { return .terminateNow }
        windowController.editor.saveNow()
        guard windowController.sync.hasSyncToFinish else { return .terminateNow }
        Task {
            await windowController.sync.finishSyncing()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // Catch up with commits or checkouts made while Notes MD was in the background.
        windowController?.git.refresh()
        windowController?.sync.appDidBecomeActive()
    }

    func applicationWillResignActive(_ notification: Notification) {
        windowController?.editor.saveNow()
        windowController?.sync.appWillResignActive()
    }

    func applicationWillTerminate(_ notification: Notification) {
        windowController?.editor.saveNow()
    }

    /// Opens a folder, or a file inside the folder that holds it.
    private func open(_ url: URL) {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return }
        if isDirectory.boolValue {
            windowController?.openFolder(url)
        } else {
            windowController?.openFolder(url.deletingLastPathComponent(), file: url)
        }
    }

    /// A path passed on the command line, as in `open -a Notes MD --args ~/notas`.
    private static func urlFromArguments() -> URL? {
        CommandLine.arguments.dropFirst()
            .first { !$0.hasPrefix("-") && FileManager.default.fileExists(atPath: $0) }
            .map { URL(fileURLWithPath: $0) }
    }

    /// Brings over the last folder and file from the app's earlier names, once.
    private static func migrateSettings() {
        let defaults = UserDefaults.standard
        guard defaults.string(forKey: "lastFolder") == nil else { return }
        for previous in ["com.urcalab.emend", "com.urcalab.folio"] {
            guard let old = UserDefaults(suiteName: previous), let folder = old.string(forKey: "lastFolder") else { continue }
            defaults.set(folder, forKey: "lastFolder")
            for key in ["lastFile", "expandedFolders"] {
                if let value = old.object(forKey: key) { defaults.set(value, forKey: key) }
            }
            return
        }
    }

    // MARK: Menu actions

    private lazy var settingsWindowController: SettingsWindowController = {
        let controller = SettingsWindowController()
        controller.onChooseRepository = { [weak self] in self?.openFolder(nil) }
        controller.onBrowseRepository = { [weak self] in
            self?.windowController?.window?.makeKeyAndOrderFront(nil)
            self?.windowController?.browseRepository(nil)
        }
        controller.currentRepository = { [weak self] in self?.windowController?.folderURL }
        controller.onDefaultFolderChanged = { [weak self] in self?.windowController?.sync.filesChanged() }
        return controller
    }()

    @objc func showSettings(_ sender: Any?) {
        settingsWindowController.refreshRepository()
        settingsWindowController.showWindow(nil)
    }

    @objc func openFolder(_ sender: Any?) {
        guard let window = windowController?.window else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose your local Git repository for Notes MD"
        if let folder = windowController?.folderURL { panel.directoryURL = folder }
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.windowController?.openFolder(url)
        }
    }

    @objc func newFile(_ sender: Any?) {
        windowController?.sidebar.front.createNote()
    }

    @objc func saveDocument(_ sender: Any?) {
        windowController?.editor.saveNow()
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(newFile(_:)):
            return windowController?.folderURL != nil
        case #selector(saveDocument(_:)):
            return windowController?.editor.fileURL != nil
        default:
            return true
        }
    }
}
