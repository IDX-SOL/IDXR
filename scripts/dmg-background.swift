import AppKit
import Foundation

let pointsW: CGFloat = 620
let pointsH: CGFloat = 420
let scale: CGFloat = 2

guard CommandLine.arguments.count > 1 else {
    fputs("usage: dmg-background.swift output.png\n", stderr)
    exit(1)
}

guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil,
    pixelsWide: Int(pointsW * scale),
    pixelsHigh: Int(pointsH * scale),
    bitsPerSample: 8,
    samplesPerPixel: 4,
    hasAlpha: true,
    isPlanar: false,
    colorSpaceName: .deviceRGB,
    bytesPerRow: 0,
    bitsPerPixel: 0
) else {
    fputs("could not create image\n", stderr)
    exit(1)
}

rep.size = NSSize(width: pointsW, height: pointsH)
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

NSColor(srgbRed: 0.945, green: 0.945, blue: 0.95, alpha: 1).setFill()
NSRect(x: 0, y: 0, width: pointsW, height: pointsH).fill()

// Drag arrow between app and Applications icons (upper half)
let arrow = NSBezierPath()
let centerX = pointsW / 2
let centerY: CGFloat = 250
NSColor(srgbRed: 0.62, green: 0.62, blue: 0.66, alpha: 1).setStroke()
arrow.lineWidth = 5
arrow.lineCapStyle = .round
arrow.lineJoinStyle = .round
arrow.move(to: NSPoint(x: centerX - 34, y: centerY))
arrow.line(to: NSPoint(x: centerX + 26, y: centerY))
arrow.move(to: NSPoint(x: centerX + 8, y: centerY + 18))
arrow.line(to: NSPoint(x: centerX + 28, y: centerY))
arrow.line(to: NSPoint(x: centerX + 8, y: centerY - 18))
arrow.stroke()

let titleAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
    .foregroundColor: NSColor(srgbRed: 0.22, green: 0.22, blue: 0.25, alpha: 1),
]
let bodyAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 11, weight: .regular),
    .foregroundColor: NSColor(srgbRed: 0.35, green: 0.35, blue: 0.40, alpha: 1),
]

let title = NSAttributedString(
    string: "First open on macOS may show a security warning — that is normal.",
    attributes: titleAttrs
)
let body = NSAttributedString(
    string: """
    1. Drag IDXR into Applications, then open it from Applications.
    2. If macOS blocks it, click Done (not Move to Trash).
    3. Open System Settings → Privacy & Security.
    4. Click Open Anyway next to IDXR, then confirm Open.
    """,
    attributes: bodyAttrs
)

let pad: CGFloat = 28
let textTop: CGFloat = 118
title.draw(in: NSRect(x: pad, y: textTop - 4, width: pointsW - pad * 2, height: 20))
body.draw(in: NSRect(x: pad, y: 18, width: pointsW - pad * 2, height: textTop - 28))

NSGraphicsContext.restoreGraphicsState()

guard let data = rep.representation(using: .png, properties: [:]) else {
    fputs("could not encode png\n", stderr)
    exit(1)
}

do {
    try data.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
} catch {
    fputs("\(error)\n", stderr)
    exit(1)
}
