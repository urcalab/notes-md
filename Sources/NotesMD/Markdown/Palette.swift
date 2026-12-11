import AppKit

/// The colors of a theme. Each one has a light and a dark variant, picked by the appearance.
struct Palette: Sendable {
    let id: String
    let name: String
    let background: NSColor
    let text: NSColor
    let secondaryText: NSColor
    /// Markdown syntax shown on the line being edited, and other quiet marks.
    let syntax: NSColor
    let link: NSColor
    /// Checked checkboxes and the insertion point.
    let accent: NSColor
    let codeBackground: NSColor
    let quoteBar: NSColor
    let rule: NSColor
    let checkboxBorder: NSColor
    /// Selected text; nil keeps the system's selection color.
    let selection: NSColor?

    static let all: [Palette] = [.system, .emerald, .paper, .ocean]

    static func named(_ id: String?) -> Palette {
        all.first { $0.id == id } ?? .system
    }

    /// The system's own colors, following the accent color chosen in System Settings.
    static let system = Palette(
        id: "system",
        name: "Default",
        background: .textBackgroundColor,
        text: .labelColor,
        secondaryText: .secondaryLabelColor,
        syntax: .tertiaryLabelColor,
        link: .linkColor,
        accent: .controlAccentColor,
        codeBackground: dynamic(light: gray(0, 0.045), dark: gray(1, 0.07)),
        quoteBar: dynamic(light: gray(0, 0.16), dark: gray(1, 0.22)),
        rule: dynamic(light: gray(0, 0.13), dark: gray(1, 0.18)),
        checkboxBorder: dynamic(light: gray(0, 0.35), dark: gray(1, 0.45)),
        selection: nil
    )

    /// Cool greens, to match the icon.
    static let emerald = Palette(
        id: "emerald",
        name: "Emerald",
        background: dynamic(light: rgb(0xF6FBF8), dark: rgb(0x0F1915)),
        text: dynamic(light: rgb(0x16241E), dark: rgb(0xE1EEE7)),
        secondaryText: dynamic(light: rgb(0x4E6A5E), dark: rgb(0x9CB8AB)),
        syntax: dynamic(light: rgb(0x98B4A8), dark: rgb(0x52705F)),
        link: dynamic(light: rgb(0x047857), dark: rgb(0x34D399)),
        accent: dynamic(light: rgb(0x059669), dark: rgb(0x34D399)),
        codeBackground: dynamic(light: rgb(0x059669, 0.075), dark: rgb(0x34D399, 0.09)),
        quoteBar: dynamic(light: rgb(0x059669, 0.45), dark: rgb(0x34D399, 0.45)),
        rule: dynamic(light: rgb(0x059669, 0.25), dark: rgb(0x34D399, 0.22)),
        checkboxBorder: dynamic(light: rgb(0x7FA594), dark: rgb(0x5F8676)),
        selection: dynamic(light: rgb(0x34D399, 0.28), dark: rgb(0x34D399, 0.30))
    )

    /// Warm paper and brown ink, easy on the eyes for long writing.
    static let paper = Palette(
        id: "paper",
        name: "Paper",
        background: dynamic(light: rgb(0xFBF6EC), dark: rgb(0x1D1A16)),
        text: dynamic(light: rgb(0x3A3128), dark: rgb(0xE9E0D1)),
        secondaryText: dynamic(light: rgb(0x75685A), dark: rgb(0xB3A794)),
        syntax: dynamic(light: rgb(0xB4A794), dark: rgb(0x6F6455)),
        link: dynamic(light: rgb(0xA4501F), dark: rgb(0xE39A62)),
        accent: dynamic(light: rgb(0xB4572B), dark: rgb(0xE39A62)),
        codeBackground: dynamic(light: rgb(0x785A32, 0.08), dark: rgb(0xE9E0D1, 0.07)),
        quoteBar: dynamic(light: rgb(0xB4572B, 0.40), dark: rgb(0xE39A62, 0.40)),
        rule: dynamic(light: rgb(0x75685A, 0.25), dark: rgb(0xE9E0D1, 0.18)),
        checkboxBorder: dynamic(light: rgb(0xA89A86), dark: rgb(0x7B705F)),
        selection: dynamic(light: rgb(0xE39A62, 0.30), dark: rgb(0xE39A62, 0.30))
    )

    /// Crisp blues.
    static let ocean = Palette(
        id: "ocean",
        name: "Ocean",
        background: dynamic(light: rgb(0xF5F8FC), dark: rgb(0x0E141D)),
        text: dynamic(light: rgb(0x1A2433), dark: rgb(0xDCE6F2)),
        secondaryText: dynamic(light: rgb(0x51627A), dark: rgb(0x96A8BF)),
        syntax: dynamic(light: rgb(0x9AAAC0), dark: rgb(0x4B5B70)),
        link: dynamic(light: rgb(0x1D4ED8), dark: rgb(0x60A5FA)),
        accent: dynamic(light: rgb(0x2563EB), dark: rgb(0x60A5FA)),
        codeBackground: dynamic(light: rgb(0x2563EB, 0.06), dark: rgb(0x60A5FA, 0.08)),
        quoteBar: dynamic(light: rgb(0x2563EB, 0.40), dark: rgb(0x60A5FA, 0.40)),
        rule: dynamic(light: rgb(0x51627A, 0.25), dark: rgb(0xDCE6F2, 0.16)),
        checkboxBorder: dynamic(light: rgb(0x8FA0B8), dark: rgb(0x5A6B82)),
        selection: dynamic(light: rgb(0x60A5FA, 0.30), dark: rgb(0x60A5FA, 0.30))
    )

    private static func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }

    private static func gray(_ white: CGFloat, _ alpha: CGFloat) -> NSColor {
        NSColor(white: white, alpha: alpha)
    }

    private static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }
}

/// The theme and appearance chosen in Settings, saved between launches.
@MainActor
enum ThemeSettings {
    enum Appearance: String, CaseIterable {
        case system, light, dark

        var title: String {
            switch self {
            case .system: "Automatic"
            case .light: "Light"
            case .dark: "Dark"
            }
        }
    }

    static let didChange = Notification.Name("NotesMDThemeDidChange")
    private static let themeKey = "theme"
    private static let appearanceKey = "appearance"

    static var palette: Palette {
        get { Palette.named(UserDefaults.standard.string(forKey: themeKey)) }
        set {
            UserDefaults.standard.set(newValue.id, forKey: themeKey)
            apply()
        }
    }

    static var appearance: Appearance {
        get { Appearance(rawValue: UserDefaults.standard.string(forKey: appearanceKey) ?? "") ?? .system }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: appearanceKey)
            apply()
        }
    }

    /// Makes the saved choices current and tells the views to redraw with them.
    static func apply() {
        Theme.palette = palette
        switch appearance {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
        NotificationCenter.default.post(name: didChange, object: nil)
    }
}
