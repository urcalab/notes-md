import AppKit
import NotesMDCore

/// The files changed since the last commit. Selecting one shows its changes; double-clicking
/// opens it for editing.
final class ChangesViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate {
    var onSelect: ((URL, GitChange) -> Void)?
    var onEdit: ((URL) -> Void)?
    var onDiscard: ((URL, GitChange) -> Void)?

    private let tableView = NSTableView()
    private let emptyLabel = NSTextField(labelWithString: "No changes since the last commit.")
    private var rows: [(url: URL, change: GitChange)] = []
    private var folders = Set<String>()
    private var folder: URL?
    private var isUpdating = false

    /// The list can get long in a folder full of untracked files; past this it's cut short.
    static let maxRows = 1000

    override func loadView() {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("change"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.style = .sourceList
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(rowDoubleClicked(_:))
        let menu = NSMenu()
        menu.addItem(withTitle: "Open in Editor", action: #selector(editFromMenu(_:)), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Show in Finder", action: #selector(revealFromMenu(_:)), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Discard Changes…", action: #selector(discardFromMenu(_:)), keyEquivalent: "").target = self
        tableView.menu = menu

        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 240, height: 600))
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.documentView = tableView

        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.lineBreakMode = .byWordWrapping
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false

        let root = NSView(frame: scrollView.frame)
        scrollView.autoresizingMask = [.width, .height]
        root.addSubview(scrollView)
        root.addSubview(emptyLabel)
        NSLayoutConstraint.activate([
            emptyLabel.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            emptyLabel.topAnchor.constraint(equalTo: root.topAnchor, constant: 40),
            emptyLabel.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, constant: -32),
        ])
        view = root
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        tableView.sizeLastColumnToFit()
    }

    var count: Int { rows.count }

    func update(status: GitStatus, folder: URL?) {
        _ = view
        self.folder = folder
        let selected = selectedRow?.url
        let prefix = (folder?.path ?? "") + "/"
        rows = status.changedPaths
            .filter { $0.hasPrefix(prefix) }
            .prefix(Self.maxRows)
            .compactMap { path in status.change(at: path).map { (URL(fileURLWithPath: path), $0) } }
        folders = Set(rows.map(\.url.path).filter(status.isUntrackedFolder))
        isUpdating = true
        tableView.reloadData()
        if let selected, let index = rows.firstIndex(where: { $0.url == selected }) {
            tableView.selectRowIndexes([index], byExtendingSelection: false)
        }
        isUpdating = false
        emptyLabel.isHidden = !rows.isEmpty
    }

    func clearSelection() {
        isUpdating = true
        tableView.deselectAll(nil)
        isUpdating = false
    }

    private var selectedRow: (url: URL, change: GitChange)? {
        tableView.selectedRow >= 0 && tableView.selectedRow < rows.count ? rows[tableView.selectedRow] : nil
    }

    private var clickedRow: (url: URL, change: GitChange)? {
        tableView.clickedRow >= 0 && tableView.clickedRow < rows.count ? rows[tableView.clickedRow] : nil
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let identifier = NSUserInterfaceItemIdentifier("changeCell")
        let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? FileCellView ?? FileCellView(identifier: identifier)
        let (url, change) = rows[row]
        let directory = url.deletingLastPathComponent().path
        let base = folder?.path ?? ""
        let location = directory == base ? "" : String(directory.dropFirst(base.count + 1))
        cell.configure(
            name: url.lastPathComponent,
            detail: location,
            symbol: folders.contains(url.path) ? "folder" : (FileKind(url) == .markdown ? "doc.text" : "doc"),
            change: change,
            isFolder: false
        )
        cell.onDiscard = DiscardChanges.isAvailable(for: change) ? { [weak self] in self?.onDiscard?(url, change) } : nil
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !isUpdating, let row = selectedRow else { return }
        onSelect?(row.url, row.change)
    }

    @objc private func rowDoubleClicked(_ sender: Any?) {
        guard let row = clickedRow, row.change != .deleted else { return }
        onEdit?(row.url)
    }

    @objc private func editFromMenu(_ sender: Any?) {
        guard let row = clickedRow, row.change != .deleted else { return }
        onEdit?(row.url)
    }

    @objc private func discardFromMenu(_ sender: Any?) {
        guard let row = clickedRow, DiscardChanges.isAvailable(for: row.change) else { return }
        onDiscard?(row.url, row.change)
    }

    @objc private func revealFromMenu(_ sender: Any?) {
        guard let row = clickedRow else { return }
        let url = row.change == .deleted ? row.url.deletingLastPathComponent() : row.url
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}

/// A row of the file tree or the changes list: icon, name, an optional dim detail, and the
/// Git status letter on the right, all tinted with the status color.
final class FileCellView: NSTableCellView {
    private let detailField = NSTextField(labelWithString: "")
    private let badge = NSTextField(labelWithString: "")
    private let discardButton = NSButton()
    private let trailing = NSStackView()
    /// Shows an arrow that discards the row's changes, when set.
    var onDiscard: (() -> Void)? {
        didSet { discardButton.isHidden = onDiscard == nil }
    }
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
        detailField.lineBreakMode = .byTruncatingHead
        detailField.textColor = .tertiaryLabelColor
        detailField.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        detailField.setContentCompressionResistancePriority(.defaultLow - 1, for: .horizontal)
        badge.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        badge.alignment = .right
        badge.setContentHuggingPriority(.required, for: .horizontal)
        badge.setContentCompressionResistancePriority(.required, for: .horizontal)
        discardButton.image = NSImage(systemSymbolName: "arrow.uturn.backward", accessibilityDescription: "Discard Changes")
        discardButton.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
        discardButton.isBordered = false
        discardButton.imagePosition = .imageOnly
        discardButton.toolTip = "Discard Changes"
        discardButton.setAccessibilityLabel("Discard Changes")
        discardButton.target = self
        discardButton.action = #selector(discardClicked(_:))
        discardButton.isHidden = true
        trailing.orientation = .horizontal
        trailing.spacing = 8
        trailing.addArrangedSubview(discardButton)
        trailing.addArrangedSubview(badge)
        trailing.setHuggingPriority(.required, for: .horizontal)
        trailing.setContentCompressionResistancePriority(.required, for: .horizontal)
        for view in [image, name, detailField, trailing] as [NSView] {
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
            detailField.leadingAnchor.constraint(equalTo: name.trailingAnchor, constant: 6),
            detailField.firstBaselineAnchor.constraint(equalTo: name.firstBaselineAnchor),
            trailing.leadingAnchor.constraint(greaterThanOrEqualTo: detailField.trailingAnchor, constant: 6),
            trailing.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            trailing.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @objc private func discardClicked(_ sender: Any?) {
        onDiscard?()
    }

    func configure(name: String, detail: String = "", symbol: String, change: GitChange?, isFolder: Bool) {
        textField?.stringValue = name
        detailField.stringValue = detail
        detailField.isHidden = detail.isEmpty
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
        discardButton.contentTintColor = selected ? .alternateSelectedControlTextColor : .secondaryLabelColor
        badge.font = .monospacedSystemFont(ofSize: isFolder ? 7 : NSFont.smallSystemFontSize, weight: .semibold)
        if change == .deleted, let textField {
            textField.attributedStringValue = NSAttributedString(string: textField.stringValue, attributes: [
                .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                .foregroundColor: textField.textColor ?? .labelColor,
                .font: textField.font ?? .systemFont(ofSize: NSFont.systemFontSize),
            ])
        }
    }
}
