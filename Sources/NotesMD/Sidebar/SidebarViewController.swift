import AppKit
import NotesMDCore

/// The left column: the folder tree and its bottom actions bar.
final class SidebarViewController: NSViewController {
    let files = FileTreeViewController()

    private let container = NSView()
    private let actions = NSStackView()
    private var actionsHeight: NSLayoutConstraint!
    /// Files and folders can be created once a folder is open.
    var hasFolder = false {
        didSet { updateActions() }
    }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 600))
        container.translatesAutoresizingMaskIntoConstraints = false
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

        addChild(files)
        files.view.frame = container.bounds
        files.view.autoresizingMask = [.width, .height]
        container.addSubview(files.view)

        actionsHeight = actions.heightAnchor.constraint(equalToConstant: StatusBarView.height)
        NSLayoutConstraint.activate([
            container.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
            container.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            container.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            container.bottomAnchor.constraint(equalTo: actions.topAnchor),
            actions.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            actions.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            actionsHeight,
        ])
        view = root
        updateActions()
    }

    private func updateActions() {
        guard isViewLoaded else { return }
        actions.isHidden = !hasFolder
        actionsHeight.constant = hasFolder ? StatusBarView.height : 0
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
}
