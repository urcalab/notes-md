// The few AppKit and UIKit differences the shared Markdown code needs: names for fonts,
// colors and images, light and dark colors, and drawing in the current graphics context.
// Both platforms draw text views with y growing downward, so the drawing code is the same.

#if canImport(AppKit)
import AppKit

public typealias PlatformFont = NSFont
public typealias PlatformColor = NSColor
public typealias PlatformImage = NSImage

extension PlatformColor {
    /// A color with a light and a dark variant, picked by the appearance it's drawn in.
    public static func dynamic(light: PlatformColor, dark: PlatformColor) -> PlatformColor {
        PlatformColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }

    static var platformText: PlatformColor { .labelColor }
    static var platformSecondaryText: PlatformColor { .secondaryLabelColor }
    static var platformTertiaryText: PlatformColor { .tertiaryLabelColor }
    static var platformLink: PlatformColor { .linkColor }
    static var platformAccent: PlatformColor { .controlAccentColor }
    static var platformBackground: PlatformColor { .textBackgroundColor }
}

enum Draw {
    static func fill(_ rect: CGRect, _ color: PlatformColor) {
        color.setFill()
        rect.fill()
    }

    static func fillRounded(_ rect: CGRect, radius: CGFloat, _ color: PlatformColor) {
        color.setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    }

    static func strokeRounded(_ rect: CGRect, radius: CGFloat, width: CGFloat, _ color: PlatformColor) {
        color.setStroke()
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        path.lineWidth = width
        path.stroke()
    }

    static func fillPolygon(_ points: [CGPoint], _ color: PlatformColor) {
        guard let first = points.first else { return }
        let path = NSBezierPath()
        path.move(to: first)
        points.dropFirst().forEach(path.line(to:))
        path.close()
        color.setFill()
        path.fill()
    }

    static func strokeLines(_ points: [CGPoint], width: CGFloat, _ color: PlatformColor) {
        guard let first = points.first else { return }
        let path = NSBezierPath()
        path.move(to: first)
        points.dropFirst().forEach(path.line(to:))
        path.lineWidth = width
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        color.setStroke()
        path.stroke()
    }

    static func wavyUnderline(from startX: CGFloat, to endX: CGFloat, y: CGFloat, _ color: PlatformColor) {
        guard endX - startX >= 2 else { return }
        let step: CGFloat = 3.2
        let amplitude: CGFloat = 1.2
        let path = NSBezierPath()
        path.move(to: NSPoint(x: startX, y: y))
        var x = startX
        var up = true
        while x < endX {
            let next = min(x + step, endX)
            let mid = (x + next) / 2
            let controlY = up ? y - amplitude : y + amplitude
            path.curve(to: NSPoint(x: next, y: y),
                       controlPoint1: NSPoint(x: mid, y: controlY),
                       controlPoint2: NSPoint(x: mid, y: controlY))
            x = next
            up.toggle()
        }
        path.lineWidth = 1.25
        path.lineCapStyle = .round
        color.setStroke()
        path.stroke()
    }

    /// Draws `image` into `rect`, clipped to rounded corners.
    static func image(_ image: PlatformImage, in rect: CGRect, radius: CGFloat) {
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).addClip()
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                   hints: [.interpolation: NSImageInterpolation.high])
        NSGraphicsContext.restoreGraphicsState()
    }
}

extension PlatformFont {
    /// The same font, also bold and/or italic.
    func adding(bold: Bool, italic: Bool) -> PlatformFont {
        var traits = fontDescriptor.symbolicTraits
        if bold { traits.insert(.bold) }
        if italic { traits.insert(.italic) }
        return PlatformFont(descriptor: fontDescriptor.withSymbolicTraits(traits), size: pointSize) ?? self
    }
}

#else
import UIKit

public typealias PlatformFont = UIFont
public typealias PlatformColor = UIColor
public typealias PlatformImage = UIImage

extension PlatformColor {
    /// A color with a light and a dark variant, picked by the interface style it's drawn in.
    public static func dynamic(light: PlatformColor, dark: PlatformColor) -> PlatformColor {
        PlatformColor { traits in traits.userInterfaceStyle == .dark ? dark : light }
    }

    static var platformText: PlatformColor { .label }
    static var platformSecondaryText: PlatformColor { .secondaryLabel }
    static var platformTertiaryText: PlatformColor { .tertiaryLabel }
    static var platformLink: PlatformColor { .link }
    static var platformAccent: PlatformColor { .tintColor }
    static var platformBackground: PlatformColor { .systemBackground }
}

enum Draw {
    static func fill(_ rect: CGRect, _ color: PlatformColor) {
        color.setFill()
        UIBezierPath(rect: rect).fill()
    }

    static func fillRounded(_ rect: CGRect, radius: CGFloat, _ color: PlatformColor) {
        color.setFill()
        UIBezierPath(roundedRect: rect, cornerRadius: radius).fill()
    }

    static func strokeRounded(_ rect: CGRect, radius: CGFloat, width: CGFloat, _ color: PlatformColor) {
        color.setStroke()
        let path = UIBezierPath(roundedRect: rect, cornerRadius: radius)
        path.lineWidth = width
        path.stroke()
    }

    static func fillPolygon(_ points: [CGPoint], _ color: PlatformColor) {
        guard let first = points.first else { return }
        let path = UIBezierPath()
        path.move(to: first)
        points.dropFirst().forEach(path.addLine(to:))
        path.close()
        color.setFill()
        path.fill()
    }

    static func strokeLines(_ points: [CGPoint], width: CGFloat, _ color: PlatformColor) {
        guard let first = points.first else { return }
        let path = UIBezierPath()
        path.move(to: first)
        points.dropFirst().forEach(path.addLine(to:))
        path.lineWidth = width
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        color.setStroke()
        path.stroke()
    }

    static func wavyUnderline(from startX: CGFloat, to endX: CGFloat, y: CGFloat, _ color: PlatformColor) {
        guard endX - startX >= 2 else { return }
        let step: CGFloat = 3.2
        let amplitude: CGFloat = 1.2
        let path = UIBezierPath()
        path.move(to: CGPoint(x: startX, y: y))
        var x = startX
        var up = true
        while x < endX {
            let next = min(x + step, endX)
            let mid = (x + next) / 2
            let controlY = up ? y - amplitude : y + amplitude
            path.addQuadCurve(to: CGPoint(x: next, y: y), controlPoint: CGPoint(x: mid, y: controlY))
            x = next
            up.toggle()
        }
        path.lineWidth = 1.25
        path.lineCapStyle = .round
        color.setStroke()
        path.stroke()
    }

    /// Draws `image` into `rect`, clipped to rounded corners.
    static func image(_ image: PlatformImage, in rect: CGRect, radius: CGFloat) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        context.saveGState()
        UIBezierPath(roundedRect: rect, cornerRadius: radius).addClip()
        image.draw(in: rect)
        context.restoreGState()
    }
}

extension PlatformFont {
    /// The same font, also bold and/or italic.
    func adding(bold: Bool, italic: Bool) -> PlatformFont {
        var traits = fontDescriptor.symbolicTraits
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        guard let descriptor = fontDescriptor.withSymbolicTraits(traits) else { return self }
        return PlatformFont(descriptor: descriptor, size: pointSize)
    }
}
#endif
