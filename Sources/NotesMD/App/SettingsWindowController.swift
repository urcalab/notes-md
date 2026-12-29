import AppKit
import NotesMDCore

/// Settings (⌘,): repository configuration, theme, appearance, and writing checker.
final class SettingsWindowController: NSWindowController {
    private let controller = SettingsViewController()

    var currentRepository: (() -> URL?)? {
        get { controller.currentRepository }
        set { controller.currentRepository = newValue }
    }
    var onChooseRepository: (() -> Void)? {
        get { controller.onChooseRepository }
        set { controller.onChooseRepository = newValue }
    }
    var onBrowseRepository: (() -> Void)? {
        get { controller.onBrowseRepository }
        set { controller.onBrowseRepository = newValue }
    }
    var onDefaultFolderChanged: (() -> Void)? {
        get { controller.onDefaultFolderChanged }
        set { controller.onDefaultFolderChanged = newValue }
    }

    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 580, height: 390),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Settings"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.contentViewController = controller
        window.center()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func refreshRepository() {
        controller.refreshRepository()
    }
}

final class SettingsViewController: NSViewController {
    var currentRepository: (() -> URL?)?
    var onChooseRepository: (() -> Void)?
    var onBrowseRepository: (() -> Void)?
    var onDefaultFolderChanged: (() -> Void)?

    private let repoPathLabel = NSTextField(labelWithString: "No repository chosen")
    private let chooseRepoButton = NSButton(title: "Choose…", target: nil, action: nil)
    private let browseRepoButton = NSButton(title: "Browse Files…", target: nil, action: nil)
    private let defaultFolderPopup = NSPopUpButton()
    private var folderOptions: [String] = [""]

    private var swatches: [ThemeSwatch] = []
    private let appearancePicker = NSSegmentedControl(
        labels: ThemeSettings.Appearance.allCases.map(\.title),
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )
    private let writingCheck = NSButton(checkboxWithTitle: "Check English spelling and grammar", target: nil, action: nil)

    override func loadView() {
        repoPathLabel.lineBreakMode = .byTruncatingMiddle
        repoPathLabel.textColor = .secondaryLabelColor
        repoPathLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        chooseRepoButton.bezelStyle = .rounded
        chooseRepoButton.target = self
        chooseRepoButton.action = #selector(chooseRepoClicked(_:))

        browseRepoButton.bezelStyle = .rounded
        browseRepoButton.target = self
        browseRepoButton.action = #selector(browseRepoClicked(_:))

        let repoButtons = NSStackView(views: [chooseRepoButton, browseRepoButton])
        repoButtons.spacing = 8

        let repoStack = NSStackView(views: [repoPathLabel, repoButtons])
        repoStack.orientation = .vertical
        repoStack.alignment = .leading
        repoStack.spacing = 6

        defaultFolderPopup.target = self
        defaultFolderPopup.action = #selector(defaultFolderChosen(_:))

        swatches = Palette.all.map { palette in
            let swatch = ThemeSwatch(palette: palette)
            swatch.target = self
            swatch.action = #selector(themeChosen(_:))
            return swatch
        }
        let themes = NSStackView(views: swatches)
        themes.spacing = 14
        themes.alignment = .top

        appearancePicker.target = self
        appearancePicker.action = #selector(appearanceChosen(_:))
        writingCheck.target = self
        writingCheck.action = #selector(writingToggled(_:))

        let grid = NSGridView(views: [
            [label("Repository:"), repoStack],
            [label("New Notes Folder:"), defaultFolderPopup],
            [label("Theme:"), themes],
            [label("Appearance:"), appearancePicker],
            [label("Writing:"), writingCheck],
        ])
        grid.rowSpacing = 20
        grid.columnSpacing = 14
        grid.column(at: 0).xPlacement = .trailing
        grid.row(at: 0).yPlacement = .top
        grid.row(at: 1).yPlacement = .center
        grid.row(at: 2).yPlacement = .top
        grid.row(at: 3).yPlacement = .center
        grid.row(at: 4).yPlacement = .center
        grid.translatesAutoresizingMaskIntoConstraints = false

        let root = NSView()
        root.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: root.topAnchor, constant: 24),
            grid.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 28),
            grid.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -28),
            grid.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -24),
            repoPathLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 390),
        ])
        view = root
        NotificationCenter.default.addObserver(self, selector: #selector(writingSettingsChanged(_:)), name: WritingSettings.didChange, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(repositoryChanged(_:)), name: MainWindowController.repositoryDidChange, object: nil)
        update()
    }

    func refreshRepository() {
        guard isViewLoaded else { return }
        updateRepositoryUI()
    }

    private func label(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.alignment = .right
        return label
    }

    private func update() {
        let current = ThemeSettings.palette.id
        for swatch in swatches { swatch.isChosen = swatch.palette.id == current }
        appearancePicker.selectedSegment = ThemeSettings.Appearance.allCases.firstIndex(of: ThemeSettings.appearance) ?? 0
        writingCheck.state = WritingSettings.isEnabled ? .on : .off
        updateRepositoryUI()
    }

    private func updateRepositoryUI() {
        let repo = currentRepository?()
        if let repo {
            repoPathLabel.stringValue = (repo.path as NSString).abbreviatingWithTildeInPath
            repoPathLabel.textColor = .labelColor
            browseRepoButton.isEnabled = true
            defaultFolderPopup.isEnabled = true

            let folders = [""] + FrontStore.allFolders(in: repo)
            folderOptions = folders
            defaultFolderPopup.removeAllItems()
            for folder in folders {
                defaultFolderPopup.addItem(withTitle: folder.isEmpty ? "Repository Root" : folder)
            }
            let selected = FrontStore.load(in: repo).defaultFolder
            if let index = folders.firstIndex(of: selected) {
                defaultFolderPopup.selectItem(at: index)
            } else {
                defaultFolderPopup.selectItem(at: 0)
            }
        } else {
            repoPathLabel.stringValue = "No repository chosen"
            repoPathLabel.textColor = .secondaryLabelColor
            browseRepoButton.isEnabled = false
            defaultFolderPopup.isEnabled = false
            defaultFolderPopup.removeAllItems()
            defaultFolderPopup.addItem(withTitle: "Repository Root")
        }
    }

    @objc private func chooseRepoClicked(_ sender: Any?) {
        onChooseRepository?()
    }

    @objc private func browseRepoClicked(_ sender: Any?) {
        onBrowseRepository?()
    }

    @objc private func defaultFolderChosen(_ sender: NSPopUpButton) {
        guard let repo = currentRepository?() else { return }
        let idx = sender.indexOfSelectedItem
        guard idx >= 0, idx < folderOptions.count else { return }
        FrontStore.setDefaultFolder(folderOptions[idx], in: repo)
        onDefaultFolderChanged?()
    }

    @objc private func repositoryChanged(_ notification: Notification) {
        updateRepositoryUI()
    }

    @objc private func themeChosen(_ sender: ThemeSwatch) {
        ThemeSettings.palette = sender.palette
        update()
    }

    @objc private func appearanceChosen(_ sender: NSSegmentedControl) {
        ThemeSettings.appearance = ThemeSettings.Appearance.allCases[sender.selectedSegment]
        update()
    }

    @objc private func writingToggled(_ sender: NSButton) {
        WritingSettings.isEnabled = sender.state == .on
    }

    @objc private func writingSettingsChanged(_ notification: Notification) {
        update()
    }
}

/// A small preview of a theme, with its name below. Clicking it chooses the theme.
final class ThemeSwatch: NSControl {
    let palette: Palette
    var isChosen = false {
        didSet { needsDisplay = true }
    }

    private static let previewSize = NSSize(width: 104, height: 70)
    private static let nameHeight: CGFloat = 22
    private static let size = NSSize(width: previewSize.width + 6, height: previewSize.height + 6 + nameHeight)

    init(palette: Palette) {
        self.palette = palette
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        setAccessibilityRole(.radioButton)
        setAccessibilityLabel(palette.name)
        toolTip = palette.name
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var intrinsicContentSize: NSSize { Self.size }

    override var isFlipped: Bool { true }

    override func mouseDown(with event: NSEvent) {
        sendAction(action, to: target)
    }

    override func draw(_ dirtyRect: NSRect) {
        let preview = NSRect(x: 3, y: 3, width: Self.previewSize.width, height: Self.previewSize.height)
        let card = NSBezierPath(roundedRect: preview, xRadius: 8, yRadius: 8)
        palette.background.setFill()
        card.fill()

        // A heading, two lines of text, a link and a checked box, in the theme's colors.
        func bar(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ color: NSColor) {
            color.setFill()
            NSBezierPath(roundedRect: NSRect(x: preview.minX + x, y: preview.minY + y, width: width, height: height),
                         xRadius: height / 2, yRadius: height / 2).fill()
        }
        bar(12, 12, 46, 8, palette.text)
        bar(12, 28, 78, 5, palette.secondaryText)
        bar(12, 39, 34, 5, palette.secondaryText)
        bar(50, 39, 32, 5, palette.link)
        let box = NSRect(x: preview.minX + 12, y: preview.minY + 51, width: 9, height: 9)
        palette.accent.setFill()
        NSBezierPath(roundedRect: box, xRadius: 2, yRadius: 2).fill()
        bar(26, 53, 40, 5, palette.syntax)

        let border = NSBezierPath(roundedRect: preview.insetBy(dx: isChosen ? -1.5 : 0.25, dy: isChosen ? -1.5 : 0.25),
                                  xRadius: isChosen ? 9.5 : 8, yRadius: isChosen ? 9.5 : 8)
        border.lineWidth = isChosen ? 3 : 0.5
        (isChosen ? NSColor.controlAccentColor : NSColor.separatorColor).setStroke()
        border.stroke()

        let name = NSAttributedString(string: palette.name, attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: isChosen ? .semibold : .regular),
            .foregroundColor: isChosen ? NSColor.labelColor : NSColor.secondaryLabelColor,
        ])
        let size = name.size()
        name.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: preview.maxY + 6))
    }
}
