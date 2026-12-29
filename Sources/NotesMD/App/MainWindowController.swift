import AppKit
import NotesMDCore

/// The single window: the file tree sidebar on the left, the editor on the right.
final class MainWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSMenuItemValidation {
    let sidebar = SidebarViewController()
    let editor = EditorViewController()
    let git = GitMonitor()
    let sync = SyncController()
    private(set) var folderURL: URL?
    private var watcher: FolderWatcher?

    private let branchButton = NSButton(title: "", target: nil, action: nil)

    static let repositoryDidChange = Notification.Name("NotesMDRepositoryDidChange")

    private static let lastFolderKey = "lastFolder"
    private static let lastFileKey = "lastFile"

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 720),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.minSize = NSSize(width: 560, height: 320)
        window.tabbingMode = .disallowed
        super.init(window: window)

        let split = NSSplitViewController()
        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.minimumThickness = 180
        sidebarItem.maximumThickness = 420
        sidebarItem.canCollapse = true
        let editorItem = NSSplitViewItem(viewController: editor)
        editorItem.minimumThickness = 360
        split.addSplitViewItem(sidebarItem)
        split.addSplitViewItem(editorItem)
        split.splitView.autosaveName = "NotesMDSplit"
        window.contentViewController = split

        setUpToolbarButtons()
        let toolbar = NSToolbar(identifier: "NotesMDToolbar")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        window.delegate = self

        window.setContentSize(NSSize(width: 1100, height: 720))
        window.center()
        window.setFrameAutosaveName("NotesMDWindow")

        let front = sidebar.front
        front.onOpenFile = { [weak self] url in self?.editFile(url) }
        front.onFocusEditor = { [weak self] in self?.editor.focus() }
        front.onDeleteFile = { [weak self] url in self?.fileWillBeDeleted(url) }
        front.onBrowseRepo = { [weak self] in self?.browseRepository(nil) }
        sidebar.onBrowseRepo = { [weak self] in self?.browseRepository(nil) }
        editor.onFileChange = { [weak self] url in self?.fileDidChange(url) }
        editor.onDidSave = { [weak self] url in self?.fileDidSave(url) }
        editor.onOpenFile = { [weak self] url in self?.editFile(url, reveal: true) }
        git.onChange = { [weak self] in self?.gitDidChange() }
        sync.onStatusChange = { [weak self] in self?.updateSyncStatus() }
        sync.willSync = { [weak self] in self?.editor.saveNow() }
        sync.didSync = { [weak self] outcome in self?.syncDidFinish(outcome) }
        updateTitle()
        updateToolbar()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    // MARK: Folder and files

    /// Connects the single Git repository at `url`, initializes its Front list if needed, and
    /// opens `file` or the most recently updated Front note.
    func openFolder(_ url: URL, file: URL? = nil) {
        let folder = url.canonical
        editor.saveNow()
        sync.leaveRepository()
        folderURL = folder
        editor.gitBase = nil
        editor.folderURL = folder
        editor.close()
        FrontStore.ensureInitialized(in: folder)
        if let file { FrontStore.touch(file.canonical, in: folder) }
        sidebar.hasFolder = true
        sidebar.front.gitStatus = nil
        sidebar.front.setRoot(folder)
        watch([folder])
        UserDefaults.standard.set(folder.path, forKey: Self.lastFolderKey)
        NotificationCenter.default.post(name: Self.repositoryDidChange, object: folder)

        let last = UserDefaults.standard.string(forKey: Self.lastFileKey).map { URL(fileURLWithPath: $0).canonical }
        let candidate = file?.canonical
            ?? (last.flatMap { $0.path.hasPrefix(folder.path + "/") && FileManager.default.fileExists(atPath: $0.path) ? $0 : nil })
            ?? sidebar.front.firstNoteURL
        if let candidate, candidate.path.hasPrefix(folder.path + "/"),
           FileManager.default.fileExists(atPath: candidate.path) {
            sidebar.front.select(candidate)
            if editor.open(candidate) { editor.focus() }
        }
        updateTitle()
        updateToolbar()

        Task { [weak self] in
            guard let self else { return }
            await self.git.open(folder)
            guard self.folderURL == folder, let repository = self.git.repository else { return }
            if let gitDirectory = self.git.gitDirectoryOutsideFolder { self.watch([folder, gitDirectory]) }
            self.editor.gitBase = { [weak self] url in await self?.git.base(for: url) ?? .none }
            self.editor.gitDidChange()
            await self.sync.setRepository(repository.root)
        }
    }

    func restoreLastFolder() -> Bool {
        guard let path = UserDefaults.standard.string(forKey: Self.lastFolderKey) else { return false }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else { return false }
        openFolder(URL(fileURLWithPath: path))
        return true
    }

    private func watch(_ urls: [URL]) {
        watcher = FolderWatcher(urls: urls) { [weak self] paths in self?.filesChanged(paths) }
    }

    /// Opens a file for editing (from the Front, Repo Browser, or a link).
    private func editFile(_ url: URL, reveal: Bool = true) {
        if let folderURL, url.canonical.path.hasPrefix(folderURL.path + "/") {
            if FrontStore.touch(url, in: folderURL) {
                sidebar.front.reload()
                sync.filesChanged()
            }
        }
        editor.open(url)
        if reveal { sidebar.front.select(url) }
    }

    private func fileDidSave(_ url: URL) {
        if let folderURL {
            FrontStore.touch(url, in: folderURL)
            sidebar.front.reload()
            sidebar.front.select(url)
            sync.filesChanged()
        }
    }

    private func fileWillBeDeleted(_ url: URL) {
        editor.itemWillBeRemoved(url)
        sync.filesChanged()
    }

    private func fileDidChange(_ url: URL?) {
        if let url { UserDefaults.standard.set(url.path, forKey: Self.lastFileKey) }
        updateTitle()
        updateToolbar()
    }

    private func filesChanged(_ paths: [String]) {
        let changed = Set(paths)
        sidebar.front.reload()
        editor.filesChanged(changed)
        git.refresh()
        // Our own commits touch the git directory; only changes to files should trigger a sync.
        let gitDirectory = git.repository?.gitDirectory.path
        if changed.contains(where: { path in gitDirectory.map { path != $0 && !path.hasPrefix($0 + "/") } ?? true }) {
            sync.filesChanged()
        }
    }

    private func gitDidChange() {
        let available = git.isActive
        sidebar.front.gitStatus = available ? git.status : nil
        editor.gitDidChange()
        updateToolbar()
    }

    private func updateTitle() {
        guard let window else { return }
        if let file = editor.fileURL {
            window.title = file.lastPathComponent
            window.representedURL = editor.fileURL
            if let folderURL {
                let parent = folderURL.deletingLastPathComponent().path
                let directory = file.deletingLastPathComponent().path
                window.subtitle = directory.hasPrefix(parent + "/") ? String(directory.dropFirst(parent.count + 1)) : directory
            } else {
                window.subtitle = ""
            }
        } else {
            window.title = folderURL?.lastPathComponent ?? "Notes MD"
            window.representedURL = nil
            window.subtitle = ""
        }
    }

    // MARK: Sync with GitHub

    private func updateSyncStatus() {
        let label = sync.label
        editor.showSync(symbol: label?.symbol, text: label?.text ?? "", help: label?.help ?? "") { [weak self] in
            guard let self else { return }
            if self.sync.isEnabled { self.sync.syncNow() } else { self.toggleSync(nil) }
        }
        updateToolbar()
    }

    private func syncDidFinish(_ outcome: GitSync.Outcome) {
        if outcome.pulled || !outcome.conflictCopies.isEmpty {
            sidebar.front.reload()
            if let file = editor.fileURL { editor.filesChanged([file.path]) }
        }
        git.refresh()
        guard let root = sync.root, !outcome.conflictCopies.isEmpty, let window else { return }
        for copy in outcome.conflictCopies {
            FrontStore.add(relativePath: copy, in: root)
        }
        sidebar.front.reload()
        let alert = NSAlert()
        alert.messageText = outcome.conflictCopies.count == 1 ? "A note changed on both sides" : "Some notes changed on both sides"
        alert.informativeText = "GitHub’s version is in the note. This Mac’s version is kept next to it:\n"
            + outcome.conflictCopies.map { "• " + (($0 as NSString).lastPathComponent) }.joined(separator: "\n")
        alert.addButton(withTitle: "OK")
        alert.beginSheetModal(for: window, completionHandler: nil)
        if let first = outcome.conflictCopies.first { sidebar.front.select(root.appendingPathComponent(first)) }
    }

    @objc func toggleSync(_ sender: Any?) {
        guard sync.isAvailable else { return }
        sync.setEnabled(!sync.isEnabled)
    }

    @objc func syncNow(_ sender: Any?) {
        sync.syncNow()
    }

    // MARK: Commands

    @objc func browseRepository(_ sender: Any?) {
        guard let folderURL, let presenter = window?.contentViewController else { return }
        let browser = RepoBrowserViewController(rootURL: folderURL)
        browser.onFrontChanged = { [weak self] in
            self?.sidebar.front.reload()
            self?.sync.filesChanged()
        }
        browser.onOpenFile = { [weak self] url in
            self?.editFile(url, reveal: true)
            self?.editor.focus()
        }
        presenter.presentAsSheet(browser)
    }

    /// Deletes the selected note from the repository and removes it from the Front.
    @objc func moveToTrash(_ sender: Any?) {
        if !sidebar.front.deleteSelection() { NSSound.beep() }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(browseRepository(_:)):
            return folderURL != nil
        case #selector(moveToTrash(_:)):
            return folderURL != nil && sidebar.front.hasSelection
        case #selector(toggleSync(_:)):
            menuItem.state = sync.isEnabled ? .on : .off
            return sync.isAvailable
        case #selector(syncNow(_:)):
            return sync.isEnabled
        default:
            return true
        }
    }

    // MARK: Window

    func windowWillClose(_ notification: Notification) {
        editor.saveNow()
    }

    func windowDidResignKey(_ notification: Notification) {
        editor.saveNow()
    }

    // MARK: Toolbar

    private func setUpToolbarButtons() {
        branchButton.bezelStyle = .toolbar
        branchButton.image = NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: "Branch")
        branchButton.imagePosition = .imageLeading
        branchButton.target = self
        branchButton.action = #selector(branchClicked(_:))
    }

    @objc private func branchClicked(_ sender: Any?) {
        if sync.isEnabled { sync.syncNow() }
    }

    private func updateToolbar() {
        let branch = git.status.branch ?? ""
        var title = branch
        if git.status.ahead > 0 { title += "  ↑\(git.status.ahead)" }
        if git.status.behind > 0 { title += "  ↓\(git.status.behind)" }
        branchButton.title = title
        branchButton.isHidden = !git.isActive || branch.isEmpty
        branchButton.toolTip = sync.isEnabled ? "Sync with GitHub (⌥⌘S)" : "Git branch"
    }

    private static let branchItem = NSToolbarItem.Identifier("branch")

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace, Self.branchItem]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [.space]
    }

    func toolbar(
        _ toolbar: NSToolbar,
        itemForItemIdentifier itemIdentifier: NSToolbarItem.Identifier,
        willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: itemIdentifier)
        switch itemIdentifier {
        case Self.branchItem:
            item.view = branchButton
            item.label = "Branch"
        default:
            return nil
        }
        return item
    }
}
