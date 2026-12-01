import AppKit
import Foundation

// AppKit bitmap: y=0 at bottom.
// Top ~55% = icons + arrow. Bottom ~40% = Gatekeeper help only.
let pointsW: CGFloat = 640
let pointsH: CGFloat = 520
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

// Help panel stays in the lower band (below Finder icon labels).
let helpPanelHeight: CGFloat = 190
let helpPanelY: CGFloat = 20
let helpPanel = NSRect(x: 28, y: helpPanelY, width: pointsW - 56, height: helpPanelHeight)

NSColor(srgbRed: 0.92, green: 0.92, blue: 0.935, alpha: 1).setFill()
let panelPath = NSBezierPath(roundedRect: helpPanel, xRadius: 12, yRadius: 12)
panelPath.fill()

let arrow = NSBezierPath()
let centerX = pointsW / 2
let centerY: CGFloat = 355
NSColor(srgbRed: 0.62, green: 0.62, blue: 0.66, alpha: 1).setStroke()
arrow.lineWidth = 5
arrow.lineCapStyle = .round
arrow.lineJoinStyle = .round
arrow.move(to: NSPoint(x: centerX - 40, y: centerY))
arrow.line(to: NSPoint(x: centerX + 32, y: centerY))
arrow.move(to: NSPoint(x: centerX + 12, y: centerY + 18))
arrow.line(to: NSPoint(x: centerX + 34, y: centerY))
arrow.line(to: NSPoint(x: centerX + 12, y: centerY - 18))
arrow.stroke()

let titleAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 13, weight: .semibold),
    .foregroundColor: NSColor(srgbRed: 0.16, green: 0.16, blue: 0.20, alpha: 1),
]
let bodyAttrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 12, weight: .regular),
    .foregroundColor: NSColor(srgbRed: 0.28, green: 0.28, blue: 0.32, alpha: 1),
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
    4. Scroll down, click Open Anyway next to IDXR, then confirm Open.
    """,
    attributes: bodyAttrs
)

let textPad: CGFloat = 18
title.draw(in: NSRect(
    x: helpPanel.minX + textPad,
    y: helpPanel.maxY - 34,
    width: helpPanel.width - textPad * 2,
    height: 20
))
body.draw(in: NSRect(
    x: helpPanel.minX + textPad,
    y: helpPanel.minY + 14,
    width: helpPanel.width - textPad * 2,
    height: helpPanel.height - 52
))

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
