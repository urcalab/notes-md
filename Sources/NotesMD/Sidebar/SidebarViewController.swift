import AppKit
import NotesMDCore

/// The left column: the folder tree, and in a Git repository a second tab with the changes.
final class SidebarViewController: NSViewController {
    enum Tab: Int { case files, changes }

    let files = FileTreeViewController()
    let changes = ChangesViewController()
    var onTabChange: ((Tab) -> Void)?

    private let picker = NSSegmentedControl(labels: ["Files", "Changes"], trackingMode: .selectOne, target: nil, action: nil)
    private let container = NSView()
    private let actions = NSStackView()
    private var actionsHeight: NSLayoutConstraint!
    /// Files and folders can be created once a folder is open.
    var hasFolder = false {
        didSet { updateActions() }
    }
    private var belowPicker: NSLayoutConstraint!
    private var belowTop: NSLayoutConstraint!

    private(set) var tab: Tab = .files

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 600))
        picker.selectedSegment = 0
        picker.segmentDistribution = .fillEqually
        picker.target = self
        picker.action = #selector(pickerChanged(_:))
        picker.translatesAutoresizingMaskIntoConstraints = false
        container.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(picker)
        root.addSubview(container)

        // New file, new folder and trash, along the bottom like the editor's status bar.
        for (symbol, tip, action) in [
            ("doc.badge.plus", "New File (⌘N)", #selector(newFile(_:))),
            ("folder.badge.plus", "New Folder (⇧⌘N)", #selector(newFolder(_:))),
            ("trash", "Move to Trash (⌘⌫)", #selector(trash(_:))),
        ] {
            let button = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: tip)!, target: self, action: action)
            button.isBordered = false
            button.bezelStyle = .accessoryBarAction
            button.contentTintColor = .secondaryLabelColor
            button.toolTip = tip
            button.setAccessibilityLabel(tip)
            button.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 12, weight: .regular)
            actions.addArrangedSubview(button)
        }
        actions.spacing = 10
        actions.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        actions.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(actions)

        for child in [files, changes] as [NSViewController] {
            addChild(child)
            child.view.frame = container.bounds
            child.view.autoresizingMask = [.width, .height]
            container.addSubview(child.view)
        }
        changes.view.isHidden = true

        actionsHeight = actions.heightAnchor.constraint(equalToConstant: StatusBarView.height)
        belowPicker = container.topAnchor.constraint(equalTo: picker.bottomAnchor, constant: 8)
        belowTop = container.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor)
        NSLayoutConstraint.activate([
            picker.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor, constant: 6),
            picker.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 12),
            picker.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -12),
            container.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            container.bottomAnchor.constraint(equalTo: actions.topAnchor),
            actions.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            actions.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            actionsHeight,
            belowTop,
        ])
        picker.isHidden = true
        view = root
        updateActions()
    }

    private func updateActions() {
        guard isViewLoaded else { return }
        let visible = hasFolder && tab == .files
        actions.isHidden = !visible
        actionsHeight.constant = visible ? StatusBarView.height : 0
    }

    @objc private func newFile(_ sender: Any?) {
        files.createItem(directory: false)
    }

    @objc private func newFolder(_ sender: Any?) {
        files.createItem(directory: true)
    }

    @objc private func trash(_ sender: Any?) {
        if !files.trashSelection() { NSSound.beep() }
    }

    /// Shows the Changes tab only inside a Git repository.
    func setGitAvailable(_ available: Bool, changeCount: Int) {
        _ = view
        picker.setLabel(changeCount > 0 ? "Changes (\(changeCount))" : "Changes", forSegment: 1)
        guard picker.isHidden == available else { return }
        picker.isHidden = !available
        belowTop.isActive = !available
        belowPicker.isActive = available
        if !available { show(.files) }
    }

    func show(_ tab: Tab) {
        _ = view
        guard tab != self.tab else { return }
        self.tab = tab
        picker.selectedSegment = tab.rawValue
        files.view.isHidden = tab != .files
        changes.view.isHidden = tab != .changes
        updateActions()
        onTabChange?(tab)
    }

    @objc private func pickerChanged(_ sender: NSSegmentedControl) {
        show(Tab(rawValue: sender.selectedSegment) ?? .files)
    }
}
