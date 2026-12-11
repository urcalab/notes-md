#!/usr/bin/env swift
// Draws the Notes MD icon and writes it as an .icns file.
//
//     swift Tools/make-icon.swift Resources/AppIcon.icns [preview.png]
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
func drawIcon() {
    // Tile, on Apple's grid: 824 × 824 centered, with a soft shadow.
    let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
    let tilePath = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)
    NSGraphicsContext.saveGraphicsState()
    let shadow = NSShadow()
    shadow.shadowColor = NSColor.black.withAlphaComponent(0.25)
    shadow.shadowBlurRadius = 18
    shadow.shadowOffset = NSSize(width: 0, height: -8)
    shadow.set()
    color(0xF4F4F2).setFill()
    tilePath.fill()
    NSGraphicsContext.restoreGraphicsState()

    NSGraphicsContext.saveGraphicsState()
    tilePath.addClip()

    // The paper.
    NSGradient(starting: color(0xFFFFFF), ending: color(0xEDEDEA))!.draw(in: tile, angle: -90)

    // The emerald band, darker at its lower edge, like the top of a pad.
    let bandHeight: CGFloat = 236
    let band = NSRect(x: tile.minX, y: tile.maxY - bandHeight, width: tile.width, height: bandHeight)
    NSGradient(starting: color(0x45E0A6), ending: color(0x0FA678))!.draw(in: band, angle: -90)
    color(0x0A7F5B, 0.55).setFill()
    NSRect(x: band.minX, y: band.minY, width: band.width, height: 5).fill()

    // Perforations just below the band.
    color(0xC4C4C0).setFill()
    let holesY = band.minY - 24
    var x = tile.minX + 22
    while x < tile.maxX {
        NSBezierPath(ovalIn: NSRect(x: x - 6.5, y: holesY - 6.5, width: 13, height: 13)).fill()
        x += 29
    }

    // Ruled lines.
    color(0xCFCFCB).setFill()
    for y: CGFloat in [548, 428, 308] {
        NSRect(x: tile.minX + 64, y: y, width: tile.width - 128, height: 7).fill()
    }
    NSGraphicsContext.restoreGraphicsState()
}

func png(size: Int) -> Data {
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
    drawIcon()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

let arguments = CommandLine.arguments.dropFirst()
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
