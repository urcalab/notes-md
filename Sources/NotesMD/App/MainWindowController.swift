import AppKit
import NotesMDCore

/// The single window: the sidebar (files and, in a Git repository, changes) on the left, the
/// editor on the right.
final class MainWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, NSMenuItemValidation {
    let sidebar = SidebarViewController()
    let editor = EditorViewController()
    let git = GitMonitor()
    let sync = SyncController()
    private(set) var folderURL: URL?
    private var watcher: FolderWatcher?

    private let branchButton = NSButton(title: "", target: nil, action: nil)
    private let compareButton = NSButton(title: "", target: nil, action: nil)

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

        let files = sidebar.files
        files.onOpenFile = { [weak self] url in self?.editFile(url) }
        files.onFocusEditor = { [weak self] in self?.editor.focus() }
        files.onItemMoved = { [weak self] old, new in self?.editor.itemMoved(from: old, to: new) }
        files.onItemWillBeRemoved = { [weak self] url in self?.editor.itemWillBeRemoved(url) }
        sidebar.changes.onSelect = { [weak self] url, change in self?.reviewFile(url, change: change) }
        sidebar.changes.onDiscard = { [weak self] url, change in self?.confirmDiscard(url, change: change) }
        sidebar.changes.onEdit = { [weak self] url in
            self?.editFile(url, reveal: true)
            self?.editor.focus()
        }
        editor.onFileChange = { [weak self] url in self?.fileDidChange(url) }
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

    /// Shows `url` in the sidebar and opens `file`, or the file that was open last time.
    func openFolder(_ url: URL, file: URL? = nil) {
        let folder = url.canonical
        editor.saveNow()
        sync.leaveRepository()
        folderURL = folder
        editor.gitBase = nil
        editor.folderURL = folder
        editor.close()
        sidebar.hasFolder = true
        sidebar.files.gitStatus = nil
        sidebar.setGitAvailable(false, changeCount: 0)
        sidebar.files.setRoot(folder)
        watch([folder])
        UserDefaults.standard.set(folder.path, forKey: Self.lastFolderKey)

        let last = UserDefaults.standard.string(forKey: Self.lastFileKey).map { URL(fileURLWithPath: $0) }
        let candidate = file?.canonical ?? last
        if let candidate, candidate.path.hasPrefix(folder.path + "/"),
           FileManager.default.fileExists(atPath: candidate.path) {
            sidebar.files.select(candidate)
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

    /// Opens a file for editing (from the tree, a link, or a double-click in Changes).
    private func editFile(_ url: URL, reveal: Bool = true) {
        editor.setShowingChanges(false)
        editor.open(url)
        sidebar.changes.clearSelection()
        // Keep the open file selected in the tree, so its buttons and ⌘⌫ act on it.
        if reveal { sidebar.files.select(url) }
    }

    /// Shows a file's changes (from the Changes list).
    private func reviewFile(_ url: URL, change: GitChange) {
        sidebar.files.clearSelection()
        if change == .deleted {
            editor.showDeletedFile(url)
        } else {
            editor.open(url)
            editor.setShowingChanges(true)
        }
    }

    private func fileDidChange(_ url: URL?) {
        if let url { UserDefaults.standard.set(url.path, forKey: Self.lastFileKey) }
        updateTitle()
        updateToolbar()
    }

    private func filesChanged(_ paths: [String]) {
        let changed = Set(paths)
        sidebar.files.refresh(changedPaths: changed)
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
        sidebar.files.gitStatus = available ? git.status : nil
        sidebar.changes.update(status: git.status, folder: folderURL)
        sidebar.setGitAvailable(available, changeCount: sidebar.changes.count)
        editor.gitDidChange()
        updateToolbar()
    }

    private func updateTitle() {
        guard let window else { return }
        if let file = editor.fileURL ?? editor.deletedFileURL {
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
    }

    private func syncDidFinish(_ outcome: GitSync.Outcome) {
        if outcome.pulled || !outcome.conflictCopies.isEmpty {
            sidebar.files.reload()
            if let file = editor.fileURL { editor.filesChanged([file.path]) }
        }
        git.refresh()
        guard let root = sync.root, !outcome.conflictCopies.isEmpty, let window else { return }
        let alert = NSAlert()
        alert.messageText = outcome.conflictCopies.count == 1 ? "A note changed on both sides" : "Some notes changed on both sides"
        alert.informativeText = "GitHub’s version is in the note. This Mac’s version is kept next to it:\n"
            + outcome.conflictCopies.map { "• " + (($0 as NSString).lastPathComponent) }.joined(separator: "\n")
        alert.addButton(withTitle: "OK")
        alert.beginSheetModal(for: window, completionHandler: nil)
        if let first = outcome.conflictCopies.first { sidebar.files.select(root.appendingPathComponent(first)) }
    }

    @objc func toggleSync(_ sender: Any?) {
        guard sync.isAvailable else { return }
        sync.setEnabled(!sync.isEnabled)
    }

    @objc func syncNow(_ sender: Any?) {
        sync.syncNow()
    }

    // MARK: Discarding changes

    private func confirmDiscard(_ url: URL, change: GitChange) {
        guard let window else { return }
        let text = DiscardChanges.confirmation(for: url, change: change, isFolder: git.status.isUntrackedFolder(url.path))
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = text.message
        alert.informativeText = text.detail
        alert.addButton(withTitle: text.button).hasDestructiveAction = change != .deleted
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            Task { await self?.discard(url, change: change) }
        }
    }

    /// Discards the changes to `url` and brings the editor and the lists up to date.
    func discard(_ url: URL, change: GitChange) async {
        guard let repository = git.repository else { return }
        editor.saveNow()
        let original = git.status.originalPath(of: url.path).map { URL(fileURLWithPath: $0) }
        if change == .untracked || change == .added || change == .renamed {
            editor.itemWillBeRemoved(url)
        }
        do {
            try await DiscardChanges.perform(url, change: change, original: original, in: repository)
        } catch {
            if let window { NSAlert(error: error).beginSheetModal(for: window, completionHandler: nil) }
        }
        sidebar.files.reload()
        await git.refreshNow()
        editor.filesChanged([url.path])
        if editor.deletedFileURL == url || (change == .renamed && original != nil) {
            if let file = change == .renamed ? original : url, FileManager.default.fileExists(atPath: file.path) {
                editFile(file)
            }
        }
    }

    // MARK: Commands

    @objc func showFiles(_ sender: Any?) {
        sidebar.show(.files)
    }

    @objc func showChangesList(_ sender: Any?) {
        sidebar.show(.changes)
    }

    /// Moves the file selected in the tree to the Trash.
    @objc func moveToTrash(_ sender: Any?) {
        sidebar.show(.files)
        if !sidebar.files.trashSelection() { NSSound.beep() }
    }

    @objc func toggleComparison(_ sender: Any?) {
        editor.setShowingChanges(!editor.isShowingChanges)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(showChangesList(_:)):
            return git.isActive
        case #selector(moveToTrash(_:)):
            return folderURL != nil && sidebar.files.hasSelection
        case #selector(toggleSync(_:)):
            menuItem.state = sync.isEnabled ? .on : .off
            return sync.isAvailable
        case #selector(syncNow(_:)):
            return sync.isEnabled
        case #selector(toggleComparison(_:)):
            menuItem.state = editor.isShowingChanges ? .on : .off
            return canCompare
        default:
            return true
        }
    }

    private var canCompare: Bool {
        git.isActive && (editor.fileURL != nil || editor.deletedFileURL != nil)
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
        branchButton.action = #selector(showChangesList(_:))
        branchButton.toolTip = "Show the changes on this branch (⌘2)"

        compareButton.bezelStyle = .toolbar
        compareButton.setButtonType(.pushOnPushOff)
        compareButton.image = NSImage(systemSymbolName: "plus.forwardslash.minus", accessibilityDescription: "Compare with Last Commit")
        compareButton.imagePosition = .imageOnly
        compareButton.target = self
        compareButton.action = #selector(toggleComparison(_:))
        compareButton.toolTip = "Compare with Last Commit (⇧⌘D)"
    }

    private func updateToolbar() {
        let branch = git.status.branch ?? ""
        var title = branch
        if git.status.ahead > 0 { title += "  ↑\(git.status.ahead)" }
        if git.status.behind > 0 { title += "  ↓\(git.status.behind)" }
        branchButton.title = title
        branchButton.isHidden = !git.isActive || branch.isEmpty
        compareButton.isHidden = !git.isActive
        compareButton.isEnabled = canCompare
        compareButton.state = editor.isShowingChanges ? .on : .off
    }

    private static let branchItem = NSToolbarItem.Identifier("branch")
    private static let compareItem = NSToolbarItem.Identifier("compare")

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.toggleSidebar, .sidebarTrackingSeparator, .flexibleSpace, Self.branchItem, Self.compareItem]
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
        case Self.compareItem:
            item.view = compareButton
            item.label = "Compare"
        default:
            return nil
        }
        return item
    }
}
