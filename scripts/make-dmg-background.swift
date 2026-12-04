#!/usr/bin/env swift
// Draws the DMG window background and writes Packaging/dmg/background.tiff
// (1x and 2x in one file, so Finder picks the sharp one on Retina screens).
//
//   swift scripts/make-dmg-background.swift [output.tiff]
//
// Layout contract with Packaging/make-dmg.sh: the window is 660 × 440 pt, the
// app icon sits at (165, 150) and the Applications link at (495, 150), both
// measured from the top-left in Finder's coordinates. The lower panel tells
// the user how to get past Gatekeeper, because an unnotarized app cannot be
// opened with right-click › Open on macOS 15 or later.
import AppKit
import Foundation

let width: CGFloat = 660, height: CGFloat = 440
let iconY: CGFloat = 150                       // Finder y of the icon centres
let appX: CGFloat = 165, applicationsX: CGFloat = 495

func render(scale: CGFloat) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                               pixelsWide: Int(width * scale), pixelsHigh: Int(height * scale),
                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: width, height: height)   // 72 dpi at 1x, 144 dpi at 2x
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = context
    // Draw in Finder's top-left coordinates so the numbers match make-dmg.sh.
    let flip = NSAffineTransform()
    flip.translateX(by: 0, yBy: height)
    flip.scaleX(by: 1, yBy: -1)
    flip.concat()
    draw()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func text(_ string: String, size: CGFloat, weight: NSFont.Weight = .regular,
          color: NSColor = .labelColor, alignment: NSTextAlignment = .left) -> NSAttributedString {
    let style = NSMutableParagraphStyle()
    style.alignment = alignment
    style.lineSpacing = 2
    return NSAttributedString(string: string, attributes: [
        .font: NSFont.systemFont(ofSize: size, weight: weight),
        .foregroundColor: color,
        .paragraphStyle: style,
    ])
}

/// Draws attributed text into a rect given in top-left coordinates.
func place(_ s: NSAttributedString, in rect: NSRect) {
    NSGraphicsContext.saveGraphicsState()
    let unflip = NSAffineTransform()
    unflip.translateX(by: 0, yBy: rect.maxY)
    unflip.scaleX(by: 1, yBy: -1)
    unflip.concat()
    s.draw(with: NSRect(x: rect.minX, y: 0, width: rect.width, height: rect.height),
           options: [.usesLineFragmentOrigin])
    NSGraphicsContext.restoreGraphicsState()
}

func draw() {
    let ink = NSColor(srgbRed: 0.11, green: 0.12, blue: 0.14, alpha: 1)
    let secondary = NSColor(srgbRed: 0.36, green: 0.38, blue: 0.42, alpha: 1)
    let accent = NSColor(srgbRed: 0.18, green: 0.42, blue: 0.94, alpha: 1)

    // Background: near-white with a faint cool tint toward the bottom.
    NSGradient(starting: NSColor(srgbRed: 0.985, green: 0.988, blue: 0.995, alpha: 1),
               ending: NSColor(srgbRed: 0.925, green: 0.94, blue: 0.965, alpha: 1))!
        .draw(in: NSRect(x: 0, y: 0, width: width, height: height), angle: 90)

    place(text("Drag CallTap to Applications", size: 15, weight: .semibold, color: ink, alignment: .center),
          in: NSRect(x: 0, y: 34, width: width, height: 22))

    // Arrow from the app icon to the Applications folder.
    accent.withAlphaComponent(0.85).set()
    let arrow = NSBezierPath()
    arrow.lineWidth = 5
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    arrow.move(to: NSPoint(x: appX + 85, y: iconY))
    arrow.line(to: NSPoint(x: applicationsX - 85, y: iconY))
    arrow.move(to: NSPoint(x: applicationsX - 101, y: iconY - 15))
    arrow.line(to: NSPoint(x: applicationsX - 85, y: iconY))
    arrow.line(to: NSPoint(x: applicationsX - 101, y: iconY + 15))
    arrow.stroke()

    // Gatekeeper panel.
    let panel = NSRect(x: 40, y: 262, width: width - 80, height: 150)
    NSColor.white.withAlphaComponent(0.85).setFill()
    let box = NSBezierPath(roundedRect: panel, xRadius: 14, yRadius: 14)
    box.fill()
    NSColor(srgbRed: 0.80, green: 0.83, blue: 0.88, alpha: 1).setStroke()
    box.lineWidth = 1
    box.stroke()

    place(text("First launch (macOS 15 and later)", size: 13, weight: .semibold, color: ink),
          in: NSRect(x: panel.minX + 20, y: panel.minY + 14, width: panel.width - 40, height: 18))

    let steps = """
    1.  Open CallTap from Applications. macOS says it cannot verify it: click Done.
    2.  Open System Settings › Privacy & Security, scroll down, click Open Anyway.
    3.  Enter your password, then click Open. You only do this once.
    """
    place(text(steps, size: 12, color: ink),
          in: NSRect(x: panel.minX + 20, y: panel.minY + 42, width: panel.width - 40, height: 64))

    place(text("Right-click › Open is not enough on macOS 15+. CallTap is open source and signed, not notarized.",
               size: 11, color: secondary),
          in: NSRect(x: panel.minX + 20, y: panel.minY + 108, width: panel.width - 40, height: 34))
}

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let output = CommandLine.arguments.count > 1
    ? URL(fileURLWithPath: CommandLine.arguments[1])
    : root.appendingPathComponent("Packaging/dmg/background.tiff")
try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)

let reps = [render(scale: 1), render(scale: 2)]
guard let tiff = NSBitmapImageRep.tiffRepresentationOfImageReps(in: reps, using: .lzw, factor: 0) else {
    fatalError("could not encode TIFF")
}
try tiff.write(to: output)
// A 2x PNG beside the TIFF in the temp folder, for reviewing the drawing.
let preview = FileManager.default.temporaryDirectory.appendingPathComponent("calltap-dmg-background.png")
try reps[1].representation(using: .png, properties: [:])!.write(to: preview)
print("wrote \(output.path)")
print("preview \(preview.path)")
