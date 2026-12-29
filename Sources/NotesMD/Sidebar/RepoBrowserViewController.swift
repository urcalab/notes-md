import AppKit
import NotesMDCore

/// Modal browser for the full Git repository: drill into folders or search files, and check the
/// ones you want on the Front.
final class RepoBrowserViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    private let rootURL: URL
    private var currentDirectory: URL
    private var items: [RepoBrowseItem] = []
    private var query = ""

    var onFrontChanged: (() -> Void)?
    var onOpenFile: ((URL) -> Void)?

    private let backButton = NSButton(title: "Back", target: nil, action: nil)
    private let pathLabel = NSTextField(labelWithString: "")
    private let searchField = NSSearchField()
    private let scrollView = NSScrollView()
    private let tableView = NSTableView()
    private let doneButton = NSButton(title: "Done", target: nil, action: nil)

    init(rootURL: URL) {
        self.rootURL = rootURL.canonical
        self.currentDirectory = rootURL.canonical
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 520, height: 460))

        backButton.bezelStyle = .rounded
        backButton.controlSize = .small
        backButton.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "Back")
        backButton.imagePosition = .imageLeading
        backButton.target = self
        backButton.action = #selector(goUp(_:))
        backButton.translatesAutoresizingMaskIntoConstraints = false

        pathLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.translatesAutoresizingMaskIntoConstraints = false

        searchField.placeholderString = "Search repository files…"
        searchField.sendsSearchStringImmediately = true
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("RepoItem"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.rowHeight = 30
        tableView.dataSource = self
        tableView.delegate = self
        tableView.target = self
        tableView.doubleAction = #selector(doubleClicked(_:))

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .bezelBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        let hint = NSTextField(labelWithString: "Check files to show them on the Front. Double-click a file to open it.")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        hint.translatesAutoresizingMaskIntoConstraints = false

        doneButton.bezelStyle = .rounded
        doneButton.keyEquivalent = "\r"
        doneButton.target = self
        doneButton.action = #selector(doneClicked(_:))
        doneButton.translatesAutoresizingMaskIntoConstraints = false

        root.addSubview(backButton)
        root.addSubview(pathLabel)
        root.addSubview(searchField)
        root.addSubview(scrollView)
        root.addSubview(hint)
        root.addSubview(doneButton)

        NSLayoutConstraint.activate([
            backButton.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            backButton.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),

            pathLabel.centerYAnchor.constraint(equalTo: backButton.centerYAnchor),
            pathLabel.leadingAnchor.constraint(equalTo: backButton.trailingAnchor, constant: 10),
            pathLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),

            searchField.topAnchor.constraint(equalTo: backButton.bottomAnchor, constant: 10),
            searchField.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            searchField.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),

            scrollView.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 10),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            scrollView.bottomAnchor.constraint(equalTo: doneButton.topAnchor, constant: -12),

            hint.centerYAnchor.constraint(equalTo: doneButton.centerYAnchor),
            hint.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            hint.trailingAnchor.constraint(lessThanOrEqualTo: doneButton.leadingAnchor, constant: -12),

            doneButton.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            doneButton.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -14),
        ])

        view = root
        preferredContentSize = NSSize(width: 520, height: 460)
        reload()
    }

    private func reload() {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            items = FrontStore.browseItems(in: rootURL, directory: currentDirectory)
            let isRoot = currentDirectory == rootURL
            backButton.isEnabled = !isRoot
            if isRoot {
                pathLabel.stringValue = rootURL.lastPathComponent
            } else if let rel = FrontStore.relativePath(of: currentDirectory, in: rootURL) {
                pathLabel.stringValue = "\(rootURL.lastPathComponent) / \(rel)"
            }
        } else {
            items = FrontStore.searchRepo(trimmed, in: rootURL)
            backButton.isEnabled = false
            pathLabel.stringValue = "Search in \(rootURL.lastPathComponent)"
        }
        tableView.reloadData()
    }

    @objc private func goUp(_ sender: Any?) {
        guard currentDirectory != rootURL else { return }
        currentDirectory = currentDirectory.deletingLastPathComponent().canonical
        reload()
    }

    @objc private func doneClicked(_ sender: Any?) {
        dismiss(nil)
    }

    @objc private func doubleClicked(_ sender: Any?) {
        let row = tableView.clickedRow
        guard row >= 0, row < items.count else { return }
        let item = items[row]
        if item.isDirectory {
            currentDirectory = item.url.canonical
            query = ""
            searchField.stringValue = ""
            reload()
        } else {
            FrontStore.add(relativePath: item.relativePath, in: rootURL)
            onFrontChanged?()
            onOpenFile?(item.url)
            dismiss(nil)
        }
    }

    @objc private func checkboxToggled(_ sender: NSButton) {
        let row = sender.tag
        guard row >= 0, row < items.count else { return }
        let item = items[row]
        guard !item.isDirectory else { return }
        if sender.state == .on {
            FrontStore.add(relativePath: item.relativePath, in: rootURL)
        } else {
            FrontStore.remove(relativePath: item.relativePath, in: rootURL)
        }
        reload()
        onFrontChanged?()
    }

    func controlTextDidChange(_ obj: Notification) {
        query = searchField.stringValue
        reload()
    }

    // MARK: NSTableViewDataSource & Delegate

    func numberOfRows(in tableView: NSTableView) -> Int {
        items.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let item = items[row]
        let cell = NSView(frame: NSRect(x: 0, y: 0, width: 460, height: 30))

        if item.isDirectory {
            let icon = NSImageView(image: NSImage(systemSymbolName: "folder", accessibilityDescription: "Folder")!)
            icon.contentTintColor = .secondaryLabelColor
            icon.translatesAutoresizingMaskIntoConstraints = false

            let label = NSTextField(labelWithString: item.name)
            label.font = .systemFont(ofSize: 13)
            label.lineBreakMode = .byTruncatingTail
            label.translatesAutoresizingMaskIntoConstraints = false

            let chevron = NSImageView(image: NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)!)
            chevron.contentTintColor = .tertiaryLabelColor
            chevron.translatesAutoresizingMaskIntoConstraints = false

            cell.addSubview(icon)
            cell.addSubview(label)
            cell.addSubview(chevron)
            NSLayoutConstraint.activate([
                icon.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
                icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                icon.widthAnchor.constraint(equalToConstant: 16),
                label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
                label.trailingAnchor.constraint(lessThanOrEqualTo: chevron.leadingAnchor, constant: -8),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                chevron.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
                chevron.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        } else {
            let checkbox = NSButton(checkboxWithTitle: "", target: self, action: #selector(checkboxToggled(_:)))
            checkbox.state = item.isInFront ? .on : .off
            checkbox.tag = row
            checkbox.translatesAutoresizingMaskIntoConstraints = false

            let titleText = query.isEmpty ? item.name : item.relativePath
            let label = NSTextField(labelWithString: titleText)
            label.font = .systemFont(ofSize: 13)
            label.lineBreakMode = .byTruncatingMiddle
            label.translatesAutoresizingMaskIntoConstraints = false

            let badge = NSTextField(labelWithString: item.isInFront ? "Front" : "")
            badge.font = .systemFont(ofSize: 11, weight: .medium)
            badge.textColor = .secondaryLabelColor
            badge.translatesAutoresizingMaskIntoConstraints = false

            cell.addSubview(checkbox)
            cell.addSubview(label)
            cell.addSubview(badge)
            NSLayoutConstraint.activate([
                checkbox.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 8),
                checkbox.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                label.leadingAnchor.constraint(equalTo: checkbox.trailingAnchor, constant: 4),
                label.trailingAnchor.constraint(lessThanOrEqualTo: badge.leadingAnchor, constant: -8),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                badge.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -8),
                badge.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
        }
        return cell
    }
}
