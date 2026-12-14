#!/usr/bin/env swift
// Draws the Notes MD icon and writes it as an .icns file.
//
//     swift Tools/make-icon.swift Resources/AppIcon.icns [preview.png]
//     swift Tools/make-icon.swift --ios iOS/NotesMD/Assets.xcassets/AppIcon.appiconset/AppIcon.png
//
// The iOS icon fills its whole square, without corners or shadow: iOS applies its own mask.
//
// A white note with an emerald band across the top, a perforated edge under it and ruled
// lines, in the spirit of the Notes app. Every size is drawn from the shapes, not scaled down
// from a bitmap, so small sizes stay sharp.

import AppKit

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
    NSColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

/// Draws the icon in a 1024 × 1024 space (the current context is scaled to the output size).
func drawIcon(fullBleed: Bool = false) {
    // Mac: a tile on Apple's grid, 824 × 824 centered, with a soft shadow. iOS: the whole square,
    // with the same proportions inside.
    let tile = fullBleed ? NSRect(x: 0, y: 0, width: 1024, height: 1024) : NSRect(x: 100, y: 100, width: 824, height: 824)
    let scale = tile.width / 824
    let tilePath = fullBleed ? NSBezierPath(rect: tile) : NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)
    if !fullBleed {
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
        shadow.shadowBlurRadius = 18
        shadow.shadowOffset = NSSize(width: 0, height: -8)
        shadow.set()
        color(0xF4F4F2).setFill()
        tilePath.fill()
        NSGraphicsContext.restoreGraphicsState()
    }

    NSGraphicsContext.saveGraphicsState()
    tilePath.addClip()

    // The paper.
    NSGradient(starting: color(0xFFFFFF), ending: color(0xEDEDEA))!.draw(in: tile, angle: -90)

    // The emerald band, darker at its lower edge, like the top of a pad.
    let bandHeight: CGFloat = 236 * scale
    let band = NSRect(x: tile.minX, y: tile.maxY - bandHeight, width: tile.width, height: bandHeight)
    NSGradient(starting: color(0x45E0A6), ending: color(0x0FA678))!.draw(in: band, angle: -90)
    color(0x0A7F5B, 0.55).setFill()
    NSRect(x: band.minX, y: band.minY, width: band.width, height: 5 * scale).fill()

    // Perforations just below the band.
    color(0xC4C4C0).setFill()
    let holesY = band.minY - 24 * scale
    let hole = 13 * scale
    var x = tile.minX + 22 * scale
    while x < tile.maxX {
        NSBezierPath(ovalIn: NSRect(x: x - hole / 2, y: holesY - hole / 2, width: hole, height: hole)).fill()
        x += 29 * scale
    }

    // Ruled lines.
    color(0xCFCFCB).setFill()
    for y: CGFloat in [548, 428, 308] {
        NSRect(x: tile.minX + 64 * scale, y: tile.minY + (y - 100) * scale, width: tile.width - 128 * scale, height: 7 * scale).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
}

func png(size: Int, fullBleed: Bool = false) -> Data {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )!
    rep.size = NSSize(width: size, height: size)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    let scale = CGFloat(size) / 1024
    NSGraphicsContext.current?.cgContext.scaleBy(x: scale, y: scale)
    drawIcon(fullBleed: fullBleed)
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

var arguments = CommandLine.arguments.dropFirst()
if arguments.first == "--ios", let output = arguments.dropFirst().first {
    // One 1024 px opaque PNG (the App Store rejects transparency); Xcode makes the other sizes.
    let data = png(size: 1024, fullBleed: true)
    let image = NSBitmapImageRep(data: data)!.cgImage!
    let context = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.draw(image, in: CGRect(x: 0, y: 0, width: 1024, height: 1024))
    let opaque = NSBitmapImageRep(cgImage: context.makeImage()!)
    try opaque.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: output))
    exit(0)
}
guard let output = arguments.first else {
    print("usage: make-icon.swift <AppIcon.icns> [preview.png]")
    exit(1)
}

let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: iconset) }
// Every size up to 512 px. The 1024 px image (512 pt @2x) would double the file for the one
// place it shows, Finder's largest preview, where macOS scales up the 512 px one instead.
for points in [16, 32, 128, 256, 512] {
    try png(size: points).write(to: iconset.appendingPathComponent("icon_\(points)x\(points).png"))
    if points < 512 {
        try png(size: points * 2).write(to: iconset.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
    }
}
if let preview = arguments.dropFirst().first {
    try png(size: 1024).write(to: URL(fileURLWithPath: preview))
}

let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", output]
try iconutil.run()
iconutil.waitUntilExit()
exit(iconutil.terminationStatus)
