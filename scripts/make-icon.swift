#!/usr/bin/env swift
// Draws the CallTap app icon and writes App/AppIcon.icns.
//
//   swift scripts/make-icon.swift [output.icns]
//
// The icon follows the macOS icon grid: an 824 pt continuous-corner squircle
// centred on a 1024 pt canvas, a soft top-to-bottom gradient, a drop shadow,
// and one white glyph (a phone handset with a waveform) drawn from paths, so
// no SF Symbol ends up in the icon (their licence forbids that). Every size
// is rendered from the vector drawing, not scaled from a bitmap, then
// `iconutil` packs the iconset.
import AppKit
import CoreGraphics
import Foundation

let canvas: CGFloat = 1024

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// The macOS app-icon outline: a superellipse (|x|^n + |y|^n = 1), which
/// matches Apple's continuous-corner tile far better than a rounded rect.
func squircle(_ rect: CGRect, exponent n: CGFloat = 4.6) -> CGPath {
    let p = CGMutablePath()
    let steps = 720
    for i in 0..<steps {
        let a = CGFloat(i) / CGFloat(steps) * 2 * .pi
        let c = cos(a), s = sin(a)
        let x = pow(abs(c), 2 / n) * (c < 0 ? -1 : 1)
        let y = pow(abs(s), 2 / n) * (s < 0 ? -1 : 1)
        let point = CGPoint(x: rect.midX + x * rect.width / 2, y: rect.midY + y * rect.height / 2)
        if i == 0 { p.move(to: point) } else { p.addLine(to: point) }
    }
    p.closeSubpath()
    return p
}

/// A classic telephone handset, as separate filled pieces (grip and two
/// cups) so overlaps never cancel out. Drawn upright around the origin with
/// the cups facing +x; the caller rotates it.
func handset() -> [CGPath] {
    let radius: CGFloat = 190, half: CGFloat = 48, span: CGFloat = 0.29 * .pi
    let grip = CGMutablePath()
    grip.addArc(center: .zero, radius: radius,
                startAngle: .pi - span, endAngle: .pi + span, clockwise: false)
    var pieces = [grip.copy(strokingWithWidth: half * 2, lineCap: .butt, lineJoin: .round, miterLimit: 1)]
    // Cup frame: +x points from the grip's tip toward the opening, -y toward
    // the middle of the grip (mirrored for the lower cup).
    let outer = radius + half, reach: CGFloat = 74
    let sag = outer - (outer * outer - reach * reach).squareRoot()   // the grip's curve over one cup
    let corners: [(CGPoint, CGFloat)] = [
        (CGPoint(x: -half, y: reach), 56),           // far end, outside
        (CGPoint(x: 84, y: reach), 56),              // far end, ear side
        (CGPoint(x: 84, y: -reach), 56),             // grip end, ear side
        (CGPoint(x: -half + sag, y: -reach), 0),     // grip end, outside: on the grip's curve
        (CGPoint(x: -half, y: 0), 0),
    ]
    for (end, mirror) in [(CGFloat.pi - span, CGFloat(1)), (.pi + span, -1)] {
        let tip = CGPoint(x: radius * cos(end), y: radius * sin(end))
        let t = CGAffineTransform(translationX: tip.x, y: tip.y)
            .rotated(by: end + .pi).scaledBy(x: 1, y: mirror)
        pieces.append(roundedPolygon(corners, transform: t))
    }
    return pieces
}

/// A closed polygon whose corners are rounded by the given radii (0 = sharp).
func roundedPolygon(_ corners: [(CGPoint, CGFloat)], transform t: CGAffineTransform) -> CGPath {
    let p = CGMutablePath()
    let n = corners.count
    let first = corners[0].0, last = corners[n - 1].0
    p.move(to: CGPoint(x: (first.x + last.x) / 2, y: (first.y + last.y) / 2), transform: t)
    for i in 0..<n {
        let (corner, r) = corners[i]
        let next = corners[(i + 1) % n].0
        if r > 0 {
            p.addArc(tangent1End: corner, tangent2End: next, radius: r, transform: t)
        } else {
            p.addLine(to: corner, transform: t)
        }
    }
    p.closeSubpath()
    return p
}

func draw(in ctx: CGContext, size: CGFloat) {
    let s = size / canvas
    ctx.scaleBy(x: s, y: s)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high

    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = squircle(tile)

    // Drop shadow under the tile, as on Apple's own icons.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: color(0x000000, 0.30))
    ctx.addPath(shape)
    ctx.setFillColor(color(0x2B57D9))
    ctx.fillPath()
    ctx.restoreGState()

    // Background: a vertical gradient, lighter at the top.
    ctx.saveGState()
    ctx.addPath(shape)
    ctx.clip()
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let bg = CGGradient(colorsSpace: space,
                        colors: [color(0x4FA3FF), color(0x2F6BF0), color(0x2445C9)] as CFArray,
                        locations: [0, 0.55, 1])!
    ctx.drawLinearGradient(bg, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    // A faint sheen in the upper half gives the tile some depth.
    let sheen = CGGradient(colorsSpace: space,
                           colors: [color(0xFFFFFF, 0.18), color(0xFFFFFF, 0)] as CFArray,
                           locations: [0, 1])!
    ctx.drawRadialGradient(sheen, startCenter: CGPoint(x: 512, y: 980), startRadius: 0,
                           endCenter: CGPoint(x: 512, y: 980), endRadius: 620, options: [])
    // Hairline inner edge, which keeps the tile crisp on dark backgrounds.
    ctx.addPath(shape)
    ctx.setStrokeColor(color(0xFFFFFF, 0.22))
    ctx.setLineWidth(3)
    ctx.strokePath()
    ctx.restoreGState()

    // Glyph: white, with a soft shadow so it sits on the tile.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 14, color: color(0x0A1F66, 0.35))
    ctx.setFillColor(color(0xFFFFFF))
    ctx.beginTransparencyLayer(auxiliaryInfo: nil)

    // Handset, lower left, cups toward the upper right like a phone at the ear.
    for piece in handset() {
        var t = CGAffineTransform(translationX: 448, y: 455).rotated(by: .pi / 4)
        ctx.addPath(piece.copy(using: &t)!)
        ctx.fillPath()
    }

    // Waveform, upper right: the call's audio being captured.
    let heights: [CGFloat] = [110, 210, 300, 190, 100]
    let barWidth: CGFloat = 38, gap: CGFloat = 24, centerY: CGFloat = 640
    var x: CGFloat = 538
    for h in heights {
        let bar = CGRect(x: x, y: centerY - h / 2, width: barWidth, height: h)
        ctx.addPath(CGPath(roundedRect: bar, cornerWidth: barWidth / 2, cornerHeight: barWidth / 2, transform: nil))
        ctx.fillPath()
        x += barWidth + gap
    }
    ctx.endTransparencyLayer()
    ctx.restoreGState()
}

func png(size: Int) -> Data {
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    draw(in: ctx, size: CGFloat(size))
    let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
    return rep.representation(using: .png, properties: [:])!
}

let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let output = CommandLine.arguments.count > 1
    ? URL(fileURLWithPath: CommandLine.arguments[1])
    : root.appendingPathComponent("App/AppIcon.icns")

let work = FileManager.default.temporaryDirectory
    .appendingPathComponent("calltap-icon-\(ProcessInfo.processInfo.processIdentifier)")
let iconset = work.appendingPathComponent("AppIcon.iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)

for base in [16, 32, 128, 256, 512] {
    try png(size: base).write(to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try png(size: base * 2).write(to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
// A full-size preview next to the iconset, handy for reviewing the drawing.
try png(size: 1024).write(to: work.appendingPathComponent("preview.png"))

let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", output.path]
try iconutil.run()
iconutil.waitUntilExit()
guard iconutil.terminationStatus == 0 else { fatalError("iconutil failed") }
print("wrote \(output.path)")
print("preview \(work.appendingPathComponent("preview.png").path)")
