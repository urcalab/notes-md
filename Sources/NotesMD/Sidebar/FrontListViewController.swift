import AppKit
import NotesMDCore

/// The left sidebar: shows only the notes on the "Front", sorted by last updated time (newest
/// first). Searching filters Front notes and also surfaces matching files from the rest of the
/// repository so clicking one brings it onto the Front.
final class FrontListViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSMenuDelegate {
    private enum Row {
        case note(NoteSummary, isFromRepo: Bool, relativeFolder: String)
        case header(String)
    }

    private(set) var rootURL: URL?
    private var frontNotes: [NoteSummary] = []
    private var rows: [Row] = []
    private var query = ""
    private var selectedURL: URL?

    var gitStatus: GitStatus? {
        didSet { if gitStatus != oldValue { tableView.reloadData() } }
    }

    var onOpenFile: ((URL) -> Void)?
    var onFocusEditor: (() -> Void)?
    var onDeleteFile: ((URL) -> Void)?
    var onBrowseRepo: (() -> Void)?

    private let searchField = NSSearchField()
    private let scrollView = NSScrollView()
    private let tableView = NSTableView()
    private let emptyStack = NSStackView()
    private let emptyLabel = NSTextField(labelWithString: "No notes on Front yet.")
    private let browseButton = NSButton(title: "Browse Repository…", target: nil, action: nil)
    private var suppressSelection = false

    var hasSelection: Bool { selectedNoteURL != nil }

    var selectedNoteURL: URL? {
        let row = tableView.selectedRow
        guard row >= 0, row < rows.count, case .note(let summary, _, _) = rows[row] else { return nil }
        return summary.url
    }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 250, height: 600))

        searchField.placeholderString = "Search notes"
        searchField.controlSize = .small
        searchField.sendsSearchStringImmediately = true
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(searchField)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("Note"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.style = .sourceList
        tableView.backgroundColor = .clear
        tableView.intercellSpacing = NSSize(width: 0, height: 2)
        tableView.allowsEmptySelection = true
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(doubleClicked(_:))
        let menu = NSMenu()
        menu.delegate = self
        tableView.menu = menu

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(scrollView)

        emptyLabel.font = .systemFont(ofSize: 12)
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        browseButton.bezelStyle = .rounded
        browseButton.controlSize = .small
        browseButton.target = self
        browseButton.action = #selector(browseClicked(_:))
        emptyStack.orientation = .vertical
        emptyStack.alignment = .centerX
        emptyStack.spacing = 8
        emptyStack.addArrangedSubview(emptyLabel)
        emptyStack.addArrangedSubview(browseButton)
        emptyStack.isHidden = true
        emptyStack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(emptyStack)

        NSLayoutConstraint.activate([
            searchField.topAnchor.constraint(equalTo: root.topAnchor, constant: 8),
            searchField.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            searchField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            scrollView.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 6),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            emptyStack.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyStack.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
        ])

        view = root
    }

    // MARK: Data

    func setRoot(_ url: URL) {
        rootURL = url.canonical
        query = ""
        searchField.stringValue = ""
        selectedURL = nil
        reload()
    }

    func reload() {
        guard let rootURL else {
            frontNotes = []
            rows = []
            tableView.reloadData()
            updateEmptyState()
            return
        }
        frontNotes = FrontStore.frontNotes(in: rootURL)
        rebuildRows()
    }

    private func rebuildRows() {
        guard let rootURL else { return }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            rows = frontNotes.map { .note($0, isFromRepo: false, relativeFolder: folderLabel(for: $0.url, in: rootURL)) }
        } else {
            let words = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
            let matchingFront = frontNotes.filter { matches($0, words: words) }
            let frontPaths = Set(frontNotes.compactMap { FrontStore.relativePath(of: $0.url, in: rootURL) })
            let repoMatches = FrontStore.searchRepo(trimmed, in: rootURL)
                .filter { !frontPaths.contains($0.relativePath) }
                .compactMap { item -> NoteSummary? in NoteIndex.summary(of: item.url, modified: item.modified) }

            var built: [Row] = matchingFront.map {
                .note($0, isFromRepo: false, relativeFolder: folderLabel(for: $0.url, in: rootURL))
            }
            if !repoMatches.isEmpty {
                built.append(.header("In Repository"))
                built.append(contentsOf: repoMatches.map {
                    .note($0, isFromRepo: true, relativeFolder: folderLabel(for: $0.url, in: rootURL))
                })
            }
            rows = built
        }

        suppressSelection = true
        tableView.reloadData()
        if let selectedURL, let index = rowIndex(for: selectedURL) {
            tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        }
        suppressSelection = false
        updateEmptyState()
    }

    private func updateEmptyState() {
        let hasRoot = rootURL != nil
        emptyStack.isHidden = !hasRoot || !rows.isEmpty
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            emptyLabel.stringValue = "No matching notes."
            browseButton.isHidden = true
        } else {
            emptyLabel.stringValue = "No notes on Front yet."
            browseButton.isHidden = false
        }
    }

    private func matches(_ note: NoteSummary, words: [String]) -> Bool {
        let haystack = note.title + "\n" + note.preview + "\n" + note.url.lastPathComponent
        if words.allSatisfy({ haystack.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }) {
            return true
        }
        if let text = try? String(contentsOf: note.url, encoding: .utf8) {
            return words.allSatisfy { text.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
        return false
    }

    private func folderLabel(for url: URL, in root: URL) -> String {
        guard let rel = FrontStore.relativePath(of: url, in: root) else { return "" }
        let dir = (rel as NSString).deletingLastPathComponent
        return dir == "." ? "" : dir
    }

    private func rowIndex(for url: URL) -> Int? {
        let target = url.canonical
        return rows.firstIndex { row in
            if case .note(let summary, _, _) = row { return summary.url.canonical == target }
            return false
        }
    }

    @discardableResult
    func select(_ url: URL) -> Bool {
        selectedURL = url.canonical
        guard let index = rowIndex(for: url) else { return false }
        suppressSelection = true
        tableView.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
        tableView.scrollRowToVisible(index)
        suppressSelection = false
        return true
    }

    var firstNoteURL: URL? { frontNotes.first?.url }

    // MARK: Actions

    @discardableResult
    func createNote() -> URL? {
        guard let rootURL else { return nil }
        let folder = FrontStore.defaultFolderURL(in: rootURL)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = NoteIndex.fileName(forTitle: "Untitled", in: folder).canonical
        do {
            try Data("# \n".utf8).write(to: url, options: .atomic)
        } catch {
            NSSound.beep()
            return nil
        }
        FrontStore.touch(url, in: rootURL)
        query = ""
        searchField.stringValue = ""
        selectedURL = url
        reload()
        onOpenFile?(url)
        onFocusEditor?()
        return url
    }

    @discardableResult
    func deleteSelection() -> Bool {
        guard let url = selectedNoteURL else { return false }
        return deleteNote(url)
    }

    @discardableResult
    func deleteNote(_ url: URL) -> Bool {
        guard let rootURL else { return false }
        let target = url.canonical
        onDeleteFile?(target)
        do {
            try FileManager.default.removeItem(at: target)
        } catch {
            if let window = view.window { NSAlert(error: error).beginSheetModal(for: window) }
            return false
        }
        FrontStore.remove(target, in: rootURL)
        if selectedURL == target { selectedURL = nil }
        reload()
        return true
    }

    @objc private func browseClicked(_ sender: Any?) {
        onBrowseRepo?()
    }

    @objc private func doubleClicked(_ sender: Any?) {
        let row = tableView.clickedRow
        guard row >= 0, row < rows.count, case .note(let summary, let isFromRepo, _) = rows[row] else { return }
        openRow(summary.url, isFromRepo: isFromRepo)
        onFocusEditor?()
    }

    private func openRow(_ url: URL, isFromRepo: Bool) {
        if isFromRepo, let rootURL {
            FrontStore.touch(url, in: rootURL)
            query = ""
            searchField.stringValue = ""
            selectedURL = url.canonical
            reload()
        } else {
            selectedURL = url.canonical
        }
        onOpenFile?(url)
    }

    // MARK: Search

    func controlTextDidChange(_ obj: Notification) {
        query = searchField.stringValue
        rebuildRows()
    }

    // MARK: Context Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = tableView.clickedRow
        guard row >= 0, row < rows.count, case .note(let summary, let isFromRepo, _) = rows[row] else { return }
        if isFromRepo {
            let addItem = NSMenuItem(title: "Add to Front", action: #selector(contextAddToFront(_:)), keyEquivalent: "")
            addItem.representedObject = summary.url
            addItem.target = self
            menu.addItem(addItem)
        } else {
            let deleteItem = NSMenuItem(title: "Delete Note", action: #selector(contextDelete(_:)), keyEquivalent: "")
            deleteItem.representedObject = summary.url
            deleteItem.target = self
            menu.addItem(deleteItem)
        }
        let revealItem = NSMenuItem(title: "Reveal in Finder", action: #selector(contextReveal(_:)), keyEquivalent: "")
        revealItem.representedObject = summary.url
        revealItem.target = self
        menu.addItem(revealItem)
    }

    @objc private func contextAddToFront(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        openRow(url, isFromRepo: true)
    }

    @objc private func contextDelete(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        deleteNote(url)
    }

    @objc private func contextReveal(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: NSTableViewDataSource & Delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if case .header = rows[row] { return true }
        return false
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        if case .header = rows[row] { return false }
        return true
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if case .header = rows[row] { return 22 }
        return 46
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch rows[row] {
        case .header(let title):
            let id = NSUserInterfaceItemIdentifier("Header")
            let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? NSTableCellView) ?? {
                let c = NSTableCellView()
                c.identifier = id
                let label = NSTextField(labelWithString: "")
                label.font = .systemFont(ofSize: 11, weight: .semibold)
                label.textColor = .secondaryLabelColor
                label.translatesAutoresizingMaskIntoConstraints = false
                c.addSubview(label)
                c.textField = label
                NSLayoutConstraint.activate([
                    label.leadingAnchor.constraint(equalTo: c.leadingAnchor, constant: 6),
                    label.trailingAnchor.constraint(equalTo: c.trailingAnchor, constant: -6),
                    label.centerYAnchor.constraint(equalTo: c.centerYAnchor),
                ])
                return c
            }()
            cell.textField?.stringValue = title
            return cell

        case .note(let summary, let isFromRepo, let relativeFolder):
            let id = NSUserInterfaceItemIdentifier("NoteCell")
            let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? FrontNoteCellView) ?? {
                let c = FrontNoteCellView()
                c.identifier = id
                return c
            }()
            let dateText = Self.shortDate(summary.modified)
            let subtitle: String
            if isFromRepo, !relativeFolder.isEmpty {
                subtitle = "\(dateText)  ·  \(relativeFolder)"
            } else if !summary.preview.isEmpty {
                subtitle = "\(dateText)  \(summary.preview)"
            } else if !relativeFolder.isEmpty {
                subtitle = "\(dateText)  ·  \(relativeFolder)"
            } else {
                subtitle = dateText
            }
            let change = gitStatus?.change(at: summary.url.canonical.path)
            cell.configure(title: summary.title, subtitle: subtitle, gitChange: change)
            return cell
        }
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !suppressSelection else { return }
        let row = tableView.selectedRow
        guard row >= 0, row < rows.count, case .note(let summary, let isFromRepo, _) = rows[row] else { return }
        openRow(summary.url, isFromRepo: isFromRepo)
    }

    static func shortDate(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return date.formatted(date: .omitted, time: .shortened) }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days == 1 { return "Yesterday" }
        if days < 7 { return date.formatted(.dateTime.weekday(.abbreviated)) }
        return date.formatted(date: .numeric, time: .omitted)
    }
}

private final class FrontNoteCellView: NSTableCellView {
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let dot = NSView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        subtitleLabel.font = .systemFont(ofSize: 11.5)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false

        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3
        dot.translatesAutoresizingMaskIntoConstraints = false

        addSubview(titleLabel)
        addSubview(subtitleLabel)
        addSubview(dot)

        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: dot.leadingAnchor, constant: -6),

            dot.centerYAnchor.constraint(equalTo: titleLabel.centerYAnchor),
            dot.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            dot.widthAnchor.constraint(equalToConstant: 6),
            dot.heightAnchor.constraint(equalToConstant: 6),

            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2),
            subtitleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            subtitleLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func configure(title: String, subtitle: String, gitChange: GitChange?) {
        titleLabel.stringValue = title
        subtitleLabel.stringValue = subtitle
        if let gitChange {
            dot.isHidden = false
            switch gitChange {
            case .added, .untracked: dot.layer?.backgroundColor = NSColor.systemGreen.cgColor
            case .modified, .renamed: dot.layer?.backgroundColor = NSColor.systemOrange.cgColor
            case .deleted, .conflicted: dot.layer?.backgroundColor = NSColor.systemRed.cgColor
            }
        } else {
            dot.isHidden = true
        }
    }
}
