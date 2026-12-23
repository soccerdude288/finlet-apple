#!/usr/bin/env swift
//
// generate-grown-icon.swift — the grown-up ALTERNATE app icon (iOS only):
// the same Playfin mark as generate-icons.swift, but brass-on-ink (the
// grown-up theme's quiet palette) instead of the sunset gradient. Emits:
//
//   MovieTime/Assets.xcassets/AppIconGrown.appiconset  (single-size 1024)
//
// Wired up via ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES in project.yml
// and `setAlternateIconName("AppIconGrown")` from grown-up Settings.
//
// Run from anywhere:  swift scripts/generate-grown-icon.swift

import AppKit
import ImageIO
import UniformTypeIdentifiers

let repoRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()   // scripts/
    .deletingLastPathComponent()   // repo root
let iosCatalog = repoRoot.appendingPathComponent("MovieTime/Assets.xcassets")
let fm = FileManager.default

let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

func rgba(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(
        colorSpace: srgb,
        components: [
            CGFloat((hex >> 16) & 0xFF) / 255,
            CGFloat((hex >> 8) & 0xFF) / 255,
            CGFloat(hex & 0xFF) / 255,
            alpha,
        ]
    )!
}

// Grown-up palette (Theme.swift Brand): inkDeep background, brass mark.
let inkDeep = rgba(0x131210)
let ink = rgba(0x232019)
let brass = rgba(0xCFA572)

func makeContext(_ width: Int, _ height: Int) -> CGContext {
    let ctx = CGContext(
        data: nil,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: srgb,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.translateBy(x: 0, y: CGFloat(height))
    ctx.scaleBy(x: 1, y: -1)
    return ctx
}

func writePNG(_ ctx: CGContext, to url: URL) {
    let image = ctx.makeImage()!
    try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, image, nil)
    CGImageDestinationFinalize(dest)
    print("  wrote \(url.path.replacingOccurrences(of: repoRoot.path + "/", with: ""))")
}

/// The exact Playfin path (viewBox 0 0 120 120), in y-down design space —
/// identical geometry to generate-icons.swift.
func finPath(in rect: CGRect) -> CGPath {
    let s = min(rect.width, rect.height) / 120
    let dx = rect.midX - 60 * s
    let dy = rect.midY - 60 * s
    func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: dx + x * s, y: dy + y * s) }

    let p = CGMutablePath()
    p.move(to: pt(40, 24))
    p.addCurve(to: pt(96, 58), control1: pt(68, 38), control2: pt(84, 48))
    p.addCurve(to: pt(96, 62), control1: pt(98, 59.5), control2: pt(98, 60.5))
    p.addCurve(to: pt(40, 96), control1: pt(84, 72), control2: pt(68, 82))
    p.addCurve(to: pt(36, 93), control1: pt(37, 97.5), control2: pt(35, 96))
    p.addCurve(to: pt(36, 27), control1: pt(46, 68), control2: pt(46, 52))
    p.addCurve(to: pt(40, 24), control1: pt(35, 24), control2: pt(37, 22.5))
    p.closeSubpath()
    return p
}

/// Faint brass wave strokes, same geometry as the kid icon's white waves.
func drawWaves(_ ctx: CGContext, width: CGFloat, height: CGFloat) {
    let sx = width / 100
    func wave(_ baseY: CGFloat, alpha: CGFloat) {
        let y = baseY / 100 * height
        let dipUp = 8.0 / 100 * height
        let p = CGMutablePath()
        p.move(to: CGPoint(x: -10 * sx, y: y))
        var control = CGPoint(x: 10 * sx, y: y - dipUp)
        p.addQuadCurve(to: CGPoint(x: 30 * sx, y: y), control: control)
        control = CGPoint(x: 50 * sx, y: y + dipUp)
        p.addQuadCurve(to: CGPoint(x: 70 * sx, y: y), control: control)
        control = CGPoint(x: 90 * sx, y: y - dipUp)
        p.addQuadCurve(to: CGPoint(x: 110 * sx, y: y), control: control)

        ctx.saveGState()
        ctx.addPath(p)
        ctx.setStrokeColor(rgba(0xCFA572, alpha))
        ctx.setLineWidth(5.0 / 100 * height)
        ctx.setLineCap(.round)
        ctx.strokePath()
        ctx.restoreGState()
    }
    wave(78, alpha: 0.10)
    wave(92, alpha: 0.06)
}

func renderGrownIcon(_ size: Int) -> CGContext {
    let ctx = makeContext(size, size)
    let s = CGFloat(size)
    // Subtle ink-on-ink vertical gradient so the tile isn't a flat slab.
    let gradient = CGGradient(
        colorsSpace: srgb,
        colors: [ink, inkDeep] as CFArray,
        locations: [0, 1]
    )!
    ctx.drawLinearGradient(
        gradient,
        start: CGPoint(x: 0, y: 0),
        end: CGPoint(x: 0, y: s),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
    drawWaves(ctx, width: s, height: s)
    let markFrame = s * 0.65
    ctx.saveGState()
    ctx.addPath(finPath(in: CGRect(
        x: (s - markFrame) / 2, y: (s - markFrame) / 2, width: markFrame, height: markFrame
    )))
    ctx.setFillColor(brass)
    ctx.fillPath()
    ctx.restoreGState()
    return ctx
}

let info = #""info" : { "author" : "xcode", "version" : 1 }"#

print("Grown-up alternate icon:")
let iconSet = iosCatalog.appendingPathComponent("AppIconGrown.appiconset")
try? fm.createDirectory(at: iconSet, withIntermediateDirectories: true)
try! """
{
  "images" : [
    {
      "filename" : "AppIconGrown-1024.png",
      "idiom" : "universal",
      "platform" : "ios",
      "size" : "1024x1024"
    }
  ],
  \(info)
}
""".data(using: .utf8)!.write(to: iconSet.appendingPathComponent("Contents.json"))
print("  wrote MovieTime/Assets.xcassets/AppIconGrown.appiconset/Contents.json")
writePNG(renderGrownIcon(1024), to: iconSet.appendingPathComponent("AppIconGrown-1024.png"))
print("Done.")
