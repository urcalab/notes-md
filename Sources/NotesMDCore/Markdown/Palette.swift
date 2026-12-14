import Foundation
import CoreGraphics

/// The colors of a theme. Each one has a light and a dark variant, picked by the appearance.
public struct Palette: @unchecked Sendable {
    public let id: String
    public let name: String
    public let background: PlatformColor
    public let text: PlatformColor
    public let secondaryText: PlatformColor
    /// Markdown syntax shown on the line being edited, and other quiet marks.
    public let syntax: PlatformColor
    public let link: PlatformColor
    /// Checked checkboxes and the insertion point.
    public let accent: PlatformColor
    public let codeBackground: PlatformColor
    public let quoteBar: PlatformColor
    public let rule: PlatformColor
    public let checkboxBorder: PlatformColor
    /// Selected text; nil keeps the system's selection color.
    public let selection: PlatformColor?

    public static let all: [Palette] = [.system, .emerald, .paper, .ocean]

    public static func named(_ id: String?) -> Palette {
        all.first { $0.id == id } ?? .system
    }

    /// The system's own colors, following the accent color chosen in System Settings.
    public static let system = Palette(
        id: "system",
        name: "Default",
        background: .platformBackground,
        text: .platformText,
        secondaryText: .platformSecondaryText,
        syntax: .platformTertiaryText,
        link: .platformLink,
        accent: .platformAccent,
        codeBackground: dynamic(light: gray(0, 0.045), dark: gray(1, 0.07)),
        quoteBar: dynamic(light: gray(0, 0.16), dark: gray(1, 0.22)),
        rule: dynamic(light: gray(0, 0.13), dark: gray(1, 0.18)),
        checkboxBorder: dynamic(light: gray(0, 0.35), dark: gray(1, 0.45)),
        selection: nil
    )

    /// Cool greens, to match the icon.
    public static let emerald = Palette(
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
    public static let paper = Palette(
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
    public static let ocean = Palette(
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

    private static func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> PlatformColor {
        let red = CGFloat((hex >> 16) & 0xFF) / 255
        let green = CGFloat((hex >> 8) & 0xFF) / 255
        let blue = CGFloat(hex & 0xFF) / 255
        #if canImport(AppKit)
        return PlatformColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
        #else
        return PlatformColor(red: red, green: green, blue: blue, alpha: alpha)
        #endif
    }

    private static func gray(_ white: CGFloat, _ alpha: CGFloat) -> PlatformColor {
        PlatformColor(white: white, alpha: alpha)
    }

    private static func dynamic(light: PlatformColor, dark: PlatformColor) -> PlatformColor {
        PlatformColor.dynamic(light: light, dark: dark)
    }
}
