import AppKit
import NotesMDCore

/// Settings (⌘,): the color theme and whether the app is light, dark or follows the system.
final class SettingsWindowController: NSWindowController {
    init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 290),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Settings"
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.contentViewController = SettingsViewController()
        window.center()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }
}

final class SettingsViewController: NSViewController {
    private var swatches: [ThemeSwatch] = []
    private let appearancePicker = NSSegmentedControl(
        labels: ThemeSettings.Appearance.allCases.map(\.title),
        trackingMode: .selectOne,
        target: nil,
        action: nil
    )
    private let writingCheck = NSButton(checkboxWithTitle: "Check English spelling and grammar", target: nil, action: nil)

    override func loadView() {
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
            [label("Theme:"), themes],
            [label("Appearance:"), appearancePicker],
            [label("Writing:"), writingCheck],
        ])
        grid.rowSpacing = 22
        grid.columnSpacing = 14
        grid.column(at: 0).xPlacement = .trailing
        grid.row(at: 0).yPlacement = .top
        grid.row(at: 1).yPlacement = .center
        grid.row(at: 2).yPlacement = .center
        grid.translatesAutoresizingMaskIntoConstraints = false

        let root = NSView()
        root.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: root.topAnchor, constant: 28),
            grid.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 28),
            grid.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -28),
            grid.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -28),
        ])
        view = root
        NotificationCenter.default.addObserver(self, selector: #selector(writingSettingsChanged(_:)), name: WritingSettings.didChange, object: nil)
        update()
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
