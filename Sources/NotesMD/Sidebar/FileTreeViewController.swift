import AppKit
import NotesMDCore

/// The folder tree. Clicking a file opens it; the context menu (and Return, ⌘⌫) create,
/// rename and trash files and folders.
final class FileTreeViewController: NSViewController, NSOutlineViewDataSource, NSOutlineViewDelegate, NSTextFieldDelegate, NSMenuDelegate {
    var onOpenFile: ((URL) -> Void)?
    var onFocusEditor: (() -> Void)?
    var onItemMoved: ((URL, URL) -> Void)?
    var onItemWillBeRemoved: ((URL) -> Void)?

    private(set) var rootURL: URL?
    /// Colors and letters for changed files; nil outside a Git repository.
    var gitStatus: GitStatus? {
        didSet {
            guard gitStatus != oldValue, renaming == nil, outlineView.numberOfRows > 0 else { return }
            outlineView.reloadData(forRowIndexes: IndexSet(integersIn: 0..<outlineView.numberOfRows), columnIndexes: [0])
        }
    }
    private var root: FileNode?
    private let outlineView = FileOutlineView()
    private var expandedPaths = Set<String>()
    /// True while the tree is rebuilt or selected from code, so it doesn't open files.
    private var isUpdating = false
    private var renaming: FileNode?
    private var focusEditorAfterRename = false

    private static let expandedKey = "expandedFolders"
    private static let movedItemType = NSPasteboard.PasteboardType("cl.urcalab.notesmd.file-tree-item")

    // MARK: View

    override func loadView() {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        column.resizingMask = .autoresizingMask
        outlineView.addTableColumn(column)
        outlineView.outlineTableColumn = column
        outlineView.headerView = nil
        outlineView.style = .sourceList
        outlineView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        outlineView.autoresizesOutlineColumn = false
        outlineView.dataSource = self
        outlineView.delegate = self
        outlineView.target = self
        outlineView.action = #selector(rowClicked(_:))
        outlineView.doubleAction = #selector(rowDoubleClicked(_:))
        outlineView.registerForDraggedTypes([Self.movedItemType])
        outlineView.setDraggingSourceOperationMask(.move, forLocal: true)
        outlineView.setDraggingSourceOperationMask([], forLocal: false)
        let menu = NSMenu()
        menu.delegate = self
        outlineView.menu = menu
        outlineView.onReturn = { [weak self] in
            guard let self, let node = self.selectedNode else { return }
            self.beginRename(node)
        }
        outlineView.onDelete = { [weak self] in
            guard let self, let node = self.selectedNode else { return }
            self.trash(node)
        }

        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 240, height: 600))
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.documentView = outlineView
        view = scrollView
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        // The single column always spans the sidebar, so names only truncate when they must.
        outlineView.sizeLastColumnToFit()
    }

    // MARK: Root and reloading

    func setRoot(_ url: URL) {
        rootURL = url
        let saved = UserDefaults.standard.stringArray(forKey: Self.expandedKey) ?? []
        expandedPaths = Set(saved.filter { $0.hasPrefix(url.path + "/") })
        reload()
        outlineView.scrollRowToVisible(0)
    }

    /// Reads the tree again, keeping expanded folders and the selection.
    func reload() {
        guard let rootURL else { return }
        let selected = selectedNode?.url
        let expanded = expandedPaths
        isUpdating = true
        defer { isUpdating = false }
        let root = FileNode(url: rootURL, isDirectory: true, parent: nil)
        self.root = root
        outlineView.reloadData()
        expandedPaths = expanded
        restoreExpansion(of: root)
        if let selected, let node = node(for: selected) {
            let row = outlineView.row(forItem: node)
            if row >= 0 { outlineView.selectRowIndexes([row], byExtendingSelection: false) }
        }
    }

    private func restoreExpansion(of node: FileNode) {
        for child in node.children where child.isDirectory && expandedPaths.contains(child.url.path) {
            outlineView.expandItem(child)
            restoreExpansion(of: child)
        }
    }

    /// Reloads the tree if any loaded folder among `paths` (or their parents) gained or lost entries.
    func refresh(changedPaths paths: Set<String>) {
        guard let root, renaming == nil else { return }
        let folders = paths.union(paths.map { ($0 as NSString).deletingLastPathComponent })
        if contentsChanged(root, in: folders) { reload() }
    }

    private func contentsChanged(_ node: FileNode, in folders: Set<String>) -> Bool {
        guard node.isDirectory, node.isLoaded else { return false }
        if folders.contains(node.url.path) {
            let onDisk = FileNode.contents(of: node.url).map { $0.url.lastPathComponent + ($0.isDirectory ? "/" : "") }
            let shown = node.children.map { $0.name + ($0.isDirectory ? "/" : "") }
            if onDisk != shown { return true }
        }
        return node.children.contains { contentsChanged($0, in: folders) }
    }

    // MARK: Selection

    private var selectedNode: FileNode? {
        outlineView.item(atRow: outlineView.selectedRow) as? FileNode
    }

    /// Expands the folders above `url` and selects it, without opening it.
    @discardableResult
    func select(_ url: URL) -> FileNode? {
        guard let node = node(for: url) else { return nil }
        isUpdating = true
        defer { isUpdating = false }
        var ancestors: [FileNode] = []
        var parent = node.parent
        while let folder = parent, folder !== root {
            ancestors.append(folder)
            parent = folder.parent
        }
        ancestors.reversed().forEach { outlineView.expandItem($0) }
        let row = outlineView.row(forItem: node)
        guard row >= 0 else { return nil }
        outlineView.selectRowIndexes([row], byExtendingSelection: false)
        outlineView.scrollRowToVisible(row)
        return node
    }

    private func node(for url: URL) -> FileNode? {
        guard let root, let rootURL else { return nil }
        let base = rootURL.pathComponents
        let components = url.canonical.pathComponents
        guard components.count > base.count, Array(components.prefix(base.count)) == base else { return nil }
        var node = root
        for name in components.dropFirst(base.count) {
            guard let next = node.children.first(where: { $0.name == name }) else { return nil }
            node = next
        }
        return node
    }

    /// Moves the selected file or folder to the Trash. Returns false if nothing is selected.
    @discardableResult
    func trashSelection() -> Bool {
        guard let node = selectedNode else { return false }
        trash(node)
        return true
    }

    var hasSelection: Bool { selectedNode != nil }

    func clearSelection() {
        isUpdating = true
        outlineView.deselectAll(nil)
        isUpdating = false
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        guard !isUpdating, let node = selectedNode, !node.isDirectory else { return }
        onOpenFile?(node.url)
    }

    @objc private func rowClicked(_ sender: Any?) {
        let row = outlineView.clickedRow
        guard row >= 0, let node = outlineView.item(atRow: row) as? FileNode, node.isDirectory else { return }
        // The disclosure triangle toggles the folder by itself.
        if let event = NSApp.currentEvent,
           outlineView.frameOfOutlineCell(atRow: row).contains(outlineView.convert(event.locationInWindow, from: nil)) {
            return
        }
        if outlineView.isItemExpanded(node) {
            outlineView.collapseItem(node)
        } else {
            outlineView.expandItem(node)
        }
    }

    @objc private func rowDoubleClicked(_ sender: Any?) {
        guard let node = outlineView.item(atRow: outlineView.clickedRow) as? FileNode, !node.isDirectory else { return }
        onFocusEditor?()
    }

    // MARK: Data source and cells

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let node = (item as? FileNode) ?? root, node.isDirectory else { return 0 }
        return node.children.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        ((item as? FileNode) ?? root!).children[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? FileNode)?.isDirectory ?? false
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let node = item as? FileNode else { return nil }
        let identifier = NSUserInterfaceItemIdentifier("file")
        let cell = outlineView.makeView(withIdentifier: identifier, owner: self) as? FileCellView ?? {
            let cell = FileCellView(identifier: identifier)
            cell.textField?.delegate = self
            return cell
        }()
        let symbol = node.isDirectory ? "folder" : (FileKind(node.url) == .markdown ? "doc.text" : "doc")
        let change = node.isDirectory ? gitStatus?.folderChange(at: node.url.path) : gitStatus?.change(at: node.url.path)
        cell.configure(name: node.name, symbol: symbol, change: change, isFolder: node.isDirectory)
        return cell
    }

    // MARK: Dragging

    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard renaming == nil, let node = item as? FileNode else { return nil }
        let pasteboardItem = NSPasteboardItem()
        pasteboardItem.setString(node.url.path, forType: Self.movedItemType)
        return pasteboardItem
    }

    func outlineView(_ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo,
                     proposedItem item: Any?, proposedChildIndex index: Int) -> NSDragOperation {
        guard dropDestination(for: info, on: item) != nil else { return [] }
        outlineView.setDropItem(item, dropChildIndex: NSOutlineViewDropOnItemIndex)
        return .move
    }

    func outlineView(_ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo,
                     item: Any?, childIndex: Int) -> Bool {
        guard let (source, destination) = dropDestination(for: info, on: item) else { return false }
        do {
            try moveItem(from: source, to: destination)
            return true
        } catch {
            present(error)
            return false
        }
    }

    private func dropDestination(for info: NSDraggingInfo, on item: Any?) -> (URL, URL)? {
        guard let sourceView = info.draggingSource as? NSOutlineView, sourceView === outlineView,
              let path = info.draggingPasteboard.string(forType: Self.movedItemType), let rootURL else { return nil }
        let folder = (item as? FileNode) ?? root
        guard let folder, folder.isDirectory else { return nil }
        let source = URL(fileURLWithPath: path)
        guard let destination = FileNode.moveDestination(for: source, into: folder.url, under: rootURL) else { return nil }
        return (source, destination)
    }

    // MARK: Expansion memory

    func outlineViewItemDidExpand(_ notification: Notification) {
        guard !isUpdating, let node = notification.userInfo?["NSObject"] as? FileNode else { return }
        expandedPaths.insert(node.url.path)
        // Reopen subfolders that were open before this folder was collapsed.
        for child in node.children where child.isDirectory && expandedPaths.contains(child.url.path) {
            outlineView.expandItem(child)
        }
        saveExpansion()
    }

    func outlineViewItemDidCollapse(_ notification: Notification) {
        guard !isUpdating, let node = notification.userInfo?["NSObject"] as? FileNode else { return }
        expandedPaths.remove(node.url.path)
        saveExpansion()
    }

    private func saveExpansion() {
        UserDefaults.standard.set(expandedPaths.sorted(), forKey: Self.expandedKey)
    }

    // MARK: Context menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard rootURL != nil else { return }
        let node = outlineView.item(atRow: outlineView.clickedRow) as? FileNode
        func add(_ title: String, _ action: Selector) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = node
            menu.addItem(item)
        }
        add("New File", #selector(newFileFromMenu(_:)))
        add("New Folder", #selector(newFolderFromMenu(_:)))
        guard node != nil else { return }
        menu.addItem(.separator())
        add("Rename", #selector(renameFromMenu(_:)))
        add("Move to Trash", #selector(trashFromMenu(_:)))
        menu.addItem(.separator())
        add("Show in Finder", #selector(revealFromMenu(_:)))
    }

    @objc private func newFileFromMenu(_ sender: NSMenuItem) {
        createItem(directory: false, near: sender.representedObject as? FileNode)
    }

    @objc private func newFolderFromMenu(_ sender: NSMenuItem) {
        createItem(directory: true, near: sender.representedObject as? FileNode)
    }

    @objc private func renameFromMenu(_ sender: NSMenuItem) {
        guard let node = sender.representedObject as? FileNode else { return }
        beginRename(node)
    }

    @objc private func trashFromMenu(_ sender: NSMenuItem) {
        guard let node = sender.representedObject as? FileNode else { return }
        trash(node)
    }

    @objc private func revealFromMenu(_ sender: NSMenuItem) {
        guard let node = sender.representedObject as? FileNode else { return }
        NSWorkspace.shared.activateFileViewerSelecting([node.url])
    }

    // MARK: File operations

    /// Creates an empty Markdown file (or a folder) next to the selection and starts naming it.
    func createItem(directory: Bool, near node: FileNode? = nil) {
        guard let rootURL else { return }
        let anchor = node ?? selectedNode
        let folder = anchor.map { $0.isDirectory ? $0.url : $0.url.deletingLastPathComponent() } ?? rootURL
        let base = directory ? "New Folder" : "Untitled"
        let suffix = directory ? "" : ".md"
        var url = folder.appendingPathComponent(base + suffix)
        var number = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base) \(number)\(suffix)")
            number += 1
        }
        do {
            if directory {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            } else {
                try Data().write(to: url, options: .withoutOverwriting)
            }
        } catch {
            present(error)
            return
        }
        reload()
        guard let created = select(url) else { return }
        if !directory { onOpenFile?(url) }
        focusEditorAfterRename = !directory
        beginRename(created)
    }

    func beginRename(_ node: FileNode) {
        let row = outlineView.row(forItem: node)
        guard row >= 0 else { return }
        outlineView.scrollRowToVisible(row)
        guard let cell = outlineView.view(atColumn: 0, row: row, makeIfNecessary: true) as? FileCellView,
              let field = cell.textField else { return }
        renaming = node
        field.isEditable = true
        field.cell?.isScrollable = true
        guard view.window?.makeFirstResponder(field) == true else {
            renaming = nil
            field.isEditable = false
            return
        }
        // Select the name without its extension, like Finder.
        let name = node.name as NSString
        let extensionLength = node.isDirectory || node.url.pathExtension.isEmpty ? 0 : (node.url.pathExtension as NSString).length + 1
        field.currentEditor()?.selectedRange = NSRange(location: 0, length: name.length - extensionLength)
    }

    /// Escape cancels the rename and keeps the old name.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard commandSelector == #selector(NSResponder.cancelOperation(_:)),
              let node = renaming, let field = control as? NSTextField else { return false }
        renaming = nil
        field.abortEditing()
        field.stringValue = node.name
        endRename(field)
        return true
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField, let node = renaming else { return }
        renaming = nil
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        defer { endRename(field) }
        guard !name.isEmpty, name != node.name, !name.contains("/"), !name.contains(":") else {
            field.stringValue = node.name
            return
        }
        let destination = URL(fileURLWithPath: node.url.deletingLastPathComponent().path + "/" + name)
        do {
            try moveItem(from: node.url, to: destination)
        } catch {
            field.stringValue = node.name
            present(error)
        }
    }

    func moveItem(from source: URL, to destination: URL) throws {
        try FileManager.default.moveItem(at: source, to: destination)
        expandedPaths = Set(expandedPaths.map { path in
            URL(fileURLWithPath: path).moved(from: source, to: destination)?.path ?? path
        })
        onItemMoved?(source, destination)
        reload()
        if let node = select(destination), var parent = node.parent {
            while parent !== root {
                expandedPaths.insert(parent.url.path)
                guard let ancestor = parent.parent else { break }
                parent = ancestor
            }
        }
        saveExpansion()
    }

    private func endRename(_ field: NSTextField) {
        field.isEditable = false
        field.cell?.isScrollable = false
        let focusEditor = focusEditorAfterRename
        focusEditorAfterRename = false
        if focusEditor { onFocusEditor?() } else { view.window?.makeFirstResponder(outlineView) }
    }

    func trash(_ node: FileNode) {
        onItemWillBeRemoved?(node.url)
        do {
            try FileManager.default.trashItem(at: node.url, resultingItemURL: nil)
        } catch {
            present(error)
        }
        reload()
    }

    private func present(_ error: Error) {
        guard let window = view.window else { return }
        NSAlert(error: error).beginSheetModal(for: window)
    }
}

/// Outline view that renames on Return and trashes on ⌘⌫, like Finder.
final class FileOutlineView: NSOutlineView {
    var onReturn: (() -> Void)?
    var onDelete: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 36, 76:
            onReturn?()
        case 51 where event.modifierFlags.contains(.command):
            onDelete?()
        default:
            super.keyDown(with: event)
        }
    }
}

extension GitChange {
    var color: NSColor {
        switch self {
        case .untracked, .added: .systemGreen
        case .renamed: .systemTeal
        case .deleted: .systemRed
        case .modified: .systemOrange
        case .conflicted: .systemPurple
        }
    }
}

/// A row of the file tree: icon, name, and the Git status indicator on the right.
final class FileCellView: NSTableCellView {
    private let badge = NSTextField(labelWithString: "")
    private var change: GitChange?
    private var isFolder = false

    convenience init(identifier: NSUserInterfaceItemIdentifier) {
        self.init(frame: .zero)
        self.identifier = identifier
        let image = NSImageView()
        let name = NSTextField(labelWithString: "")
        name.lineBreakMode = .byTruncatingMiddle
        name.usesSingleLineMode = true
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        badge.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        badge.alignment = .right
        badge.setContentHuggingPriority(.required, for: .horizontal)
        badge.setContentCompressionResistancePriority(.required, for: .horizontal)
        for view in [image, name, badge] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        imageView = image
        textField = name
        NSLayoutConstraint.activate([
            image.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            image.centerYAnchor.constraint(equalTo: centerYAnchor),
            image.widthAnchor.constraint(equalToConstant: 16),
            image.heightAnchor.constraint(equalToConstant: 16),
            name.leadingAnchor.constraint(equalTo: image.trailingAnchor, constant: 5),
            name.centerYAnchor.constraint(equalTo: centerYAnchor),
            badge.leadingAnchor.constraint(greaterThanOrEqualTo: name.trailingAnchor, constant: 6),
            badge.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            badge.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    func configure(name: String, symbol: String, change: GitChange?, isFolder: Bool) {
        textField?.stringValue = name
        imageView?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        self.change = change
        self.isFolder = isFolder
        // Folders get a dot for "something inside changed"; files get the status letter.
        badge.stringValue = change.map { isFolder ? "●" : $0.letter } ?? ""
        badge.toolTip = change?.label
        applyColors()
    }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { applyColors() }
    }

    private func applyColors() {
        let selected = backgroundStyle == .emphasized
        let tint = change?.color
        textField?.textColor = selected ? .alternateSelectedControlTextColor : (tint.map { isFolder ? .labelColor : $0 } ?? .labelColor)
        badge.textColor = selected ? .alternateSelectedControlTextColor : (tint ?? .secondaryLabelColor)
        badge.font = .monospacedSystemFont(ofSize: isFolder ? 7 : NSFont.smallSystemFontSize, weight: .semibold)
    }
}
