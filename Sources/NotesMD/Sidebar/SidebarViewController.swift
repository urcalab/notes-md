import AppKit
import NotesMDCore

/// The left column: the Front list (recently updated notes) and its bottom actions bar.
final class SidebarViewController: NSViewController {
    let front = FrontListViewController()

    private let container = NSView()
    private let actions = NSStackView()
    private var actionsHeight: NSLayoutConstraint!
    var onBrowseRepo: (() -> Void)?
    /// Actions are enabled once a repository is chosen.
    var hasFolder = false {
        didSet { updateActions() }
    }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 250, height: 600))
        container.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(container)

        for (symbol, tip, action) in [
            ("square.and.pencil", "New Note (⌘N)", #selector(newNote(_:))),
            ("folder", "Browse Repository… (⇧⌘O)", #selector(browseRepo(_:))),
            ("trash", "Delete Note (⌘⌫)", #selector(deleteNote(_:))),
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

        addChild(front)
        front.view.frame = container.bounds
        front.view.autoresizingMask = [.width, .height]
        container.addSubview(front.view)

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

    @objc private func newNote(_ sender: Any?) {
        front.createNote()
    }

    @objc private func browseRepo(_ sender: Any?) {
        onBrowseRepo?()
    }

    @objc private func deleteNote(_ sender: Any?) {
        if !front.deleteSelection() { NSSound.beep() }
    }
}
