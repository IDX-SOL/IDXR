import AppKit
import Foundation

let pointsW: CGFloat = 600
let pointsH: CGFloat = 340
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

let arrow = NSBezierPath()
let centerX = pointsW / 2
let centerY = pointsH / 2 + 18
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
