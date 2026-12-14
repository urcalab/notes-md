import AppKit
import NotesMDCore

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
