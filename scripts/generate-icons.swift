#!/usr/bin/env swift
//
// generate-icons.swift — draws the Finlet "Playfin" brand mark with
// CoreGraphics and emits the app-icon assets for both targets:
//
//   MovieTime/Assets.xcassets/AppIcon.appiconset       iOS single-size 1024
//   FinletTV/Assets.xcassets/App Icon & Top Shelf Image.brandassets
//     App Icon.imagestack            400x240 @1x/@2x, Back/Middle/Front layers
//     App Icon - App Store.imagestack  1280x768 @1x, same layers
//     Top Shelf Image(.Wide).imageset   1920x720 / 2320x720 @1x/@2x
//
// Layers: Back = sunset gradient, Middle = faint wave strokes, Front = mark +
// wordmark lockup (parallax separates them on tvOS). The iOS icon is the flat
// composite: gradient + waves + white mark at ~65% width.
//
// Run from anywhere:  swift scripts/generate-icons.swift

import AppKit
import CoreText
import ImageIO
import UniformTypeIdentifiers

// MARK: - Paths

let repoRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent()   // scripts/
    .deletingLastPathComponent()   // repo root
let iosCatalog = repoRoot.appendingPathComponent("MovieTime/Assets.xcassets")
let tvCatalog = repoRoot.appendingPathComponent("FinletTV/Assets.xcassets")
let fm = FileManager.default

// MARK: - Drawing helpers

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

// `--fork` renders the SAME mark, waves and geometry in a cool gradient and
// writes only Finlet/Assets.xcassets — the iOS 26 fork's icon.
//
// Both apps are called Finlet and both install on the same home screen, so
// something has to tell them apart at a glance. Shade, not shape: a different
// mark would read as a different product, and the fork is the same product.
// Warm sunset = the shipping app, cool water = the fork.
//
// It is a flag on this script rather than a second script because the fin
// geometry, wave strokes and framing are the brand; a copy of them would
// drift the first time one side is touched.
let isFork = CommandLine.arguments.contains("--fork")

let sun = isFork ? rgba(0x6FE3FF) : rgba(0xFFCF3D)
let coral = isFork ? rgba(0x4C6BFF) : rgba(0xFF7EC7)
let white = rgba(0xFFFFFF)

/// A context whose coordinate space is flipped to y-down ("design space"),
/// matching the SVG geometry in the brand handoff.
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

/// The exact Playfin path (viewBox 0 0 120 120), in y-down design space.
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

/// Sunset gradient, 135deg (top-left → bottom-right).
func drawGradient(_ ctx: CGContext, width: CGFloat, height: CGFloat) {
    let gradient = CGGradient(
        colorsSpace: srgb,
        colors: [sun, coral] as CFArray,
        locations: [0, 1]
    )!
    ctx.drawLinearGradient(
        gradient,
        start: CGPoint(x: 0, y: 0),
        end: CGPoint(x: width, y: height),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )
}

/// Two faint white wave strokes along the bottom (brand sheet geometry:
/// viewBox-100 quadratics at y=78 and y=92, stroke 5, 18% opacity).
func drawWaves(_ ctx: CGContext, width: CGFloat, height: CGFloat) {
    // Scale the 100-unit viewBox like CSS background "slice": x spans the
    // width; y positions are fractions of the height.
    let sx = width / 100
    func wave(_ baseY: CGFloat, alpha: CGFloat) {
        let y = baseY / 100 * height
        let dipUp = 8.0 / 100 * height
        let p = CGMutablePath()
        p.move(to: CGPoint(x: -10 * sx, y: y))
        var control = CGPoint(x: 10 * sx, y: y - dipUp)
        p.addQuadCurve(to: CGPoint(x: 30 * sx, y: y), control: control)
        // SVG "T" segments reflect the previous control point.
        control = CGPoint(x: 50 * sx, y: y + dipUp)
        p.addQuadCurve(to: CGPoint(x: 70 * sx, y: y), control: control)
        control = CGPoint(x: 90 * sx, y: y - dipUp)
        p.addQuadCurve(to: CGPoint(x: 110 * sx, y: y), control: control)

        ctx.saveGState()
        ctx.addPath(p)
        ctx.setStrokeColor(rgba(0xFFFFFF, alpha))
        ctx.setLineWidth(5.0 / 100 * height)
        ctx.setLineCap(.round)
        ctx.strokePath()
        ctx.restoreGState()
    }
    wave(78, alpha: 0.18)
    wave(92, alpha: 0.11)
}

func drawFin(_ ctx: CGContext, rect: CGRect, color: CGColor) {
    ctx.saveGState()
    ctx.addPath(finPath(in: rect))
    ctx.setFillColor(color)
    ctx.fillPath()
    ctx.restoreGState()
}

/// "finlet" in SF Rounded semibold (the kid wordmark substitution).
func wordmarkLine(size: CGFloat) -> CTLine {
    let base = NSFont.systemFont(ofSize: size, weight: .semibold)
    let font: NSFont
    if let desc = base.fontDescriptor.withDesign(.rounded), let rounded = NSFont(descriptor: desc, size: size) {
        font = rounded
    } else {
        font = base
    }
    let attributes: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: NSColor.white,
        .kern: size * 0.033,  // letter-spacing 0.8 @ 24pt, scaled
    ]
    let attributed = NSAttributedString(string: "finlet", attributes: attributes)
    return CTLineCreateWithAttributedString(attributed)
}

func wordmarkWidth(_ line: CTLine) -> CGFloat {
    CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
}

/// Draws text into the y-down context (un-flips locally so glyphs are upright).
func drawLine(_ ctx: CGContext, _ line: CTLine, at baseline: CGPoint) {
    ctx.saveGState()
    ctx.translateBy(x: baseline.x, y: baseline.y)
    ctx.scaleBy(x: 1, y: -1)
    ctx.textPosition = .zero
    CTLineDraw(line, ctx)
    ctx.restoreGState()
}

// MARK: - Compositions

/// iOS icon: full-bleed gradient square (iOS masks the corners), waves,
/// white mark frame at ~65% width.
func renderIOSIcon(_ size: Int) -> CGContext {
    let ctx = makeContext(size, size)
    let s = CGFloat(size)
    drawGradient(ctx, width: s, height: s)
    drawWaves(ctx, width: s, height: s)
    let markFrame = s * 0.65
    drawFin(ctx, rect: CGRect(x: (s - markFrame) / 2, y: (s - markFrame) / 2, width: markFrame, height: markFrame), color: white)
    return ctx
}

/// tvOS stack layers (transparent except Back, which must be opaque).
func renderBack(_ w: Int, _ h: Int) -> CGContext {
    let ctx = makeContext(w, h)
    drawGradient(ctx, width: CGFloat(w), height: CGFloat(h))
    return ctx
}

func renderMiddle(_ w: Int, _ h: Int) -> CGContext {
    let ctx = makeContext(w, h)
    drawWaves(ctx, width: CGFloat(w), height: CGFloat(h))
    return ctx
}

/// Front layer / top-shelf lockup: mark + wordmark, horizontally centered.
func drawLockup(_ ctx: CGContext, w: CGFloat, h: CGFloat, markFrame: CGFloat, textSize: CGFloat) {
    let line = wordmarkLine(size: textSize)
    let textWidth = wordmarkWidth(line)
    let gap = markFrame * 0.02  // the 120-box already pads the mark heavily
    let total = markFrame + gap + textWidth
    let originX = (w - total) / 2
    let midY = h / 2
    drawFin(ctx, rect: CGRect(x: originX, y: midY - markFrame / 2, width: markFrame, height: markFrame), color: white)
    // Optical baseline: centered cap height.
    drawLine(ctx, line, at: CGPoint(x: originX + markFrame + gap, y: midY + textSize * 0.36))
}

func renderFront(_ w: Int, _ h: Int) -> CGContext {
    let ctx = makeContext(w, h)
    drawLockup(ctx, w: CGFloat(w), h: CGFloat(h), markFrame: CGFloat(h) * 0.62, textSize: CGFloat(h) * 0.30)
    return ctx
}

/// Top shelf: flat composite (gradient + waves + lockup).
func renderShelf(_ w: Int, _ h: Int) -> CGContext {
    let ctx = makeContext(w, h)
    drawGradient(ctx, width: CGFloat(w), height: CGFloat(h))
    drawWaves(ctx, width: CGFloat(w), height: CGFloat(h))
    drawLockup(ctx, w: CGFloat(w), h: CGFloat(h), markFrame: CGFloat(h) * 0.52, textSize: CGFloat(h) * 0.24)
    return ctx
}

// MARK: - Asset catalog plumbing

let info = #""info" : { "author" : "xcode", "version" : 1 }"#

func write(_ text: String, to url: URL) {
    try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try! text.data(using: .utf8)!.write(to: url)
    print("  wrote \(url.path.replacingOccurrences(of: repoRoot.path + "/", with: ""))")
}

// MARK: Fork catalog (--fork)

if isFork {
    let forkSet = repoRoot
        .appendingPathComponent("Finlet/Assets.xcassets/AppIcon.appiconset")
    print("Finlet (iOS 26 fork) app icon:")
    write(
        """
        {
          "images" : [
            {
              "filename" : "AppIcon-1024.png",
              "idiom" : "universal",
              "platform" : "ios",
              "size" : "1024x1024"
            }
          ],
          \(info)
        }
        """,
        to: forkSet.appendingPathComponent("Contents.json")
    )
    writePNG(renderIOSIcon(1024), to: forkSet.appendingPathComponent("AppIcon-1024.png"))
    // Deliberately does NOT fall through: the 16 app's icons must not be
    // rewritten in the cool palette by a run meant for the fork.
    exit(0)
}

// MARK: iOS catalog

print("iOS app icon:")
write("{ \(info) }", to: iosCatalog.appendingPathComponent("Contents.json"))

let appIconSet = iosCatalog.appendingPathComponent("AppIcon.appiconset")
write(
    """
    {
      "images" : [
        {
          "filename" : "AppIcon-1024.png",
          "idiom" : "universal",
          "platform" : "ios",
          "size" : "1024x1024"
        }
      ],
      \(info)
    }
    """,
    to: appIconSet.appendingPathComponent("Contents.json")
)
writePNG(renderIOSIcon(1024), to: appIconSet.appendingPathComponent("AppIcon-1024.png"))

// MARK: tvOS catalog

print("tvOS brand assets:")
write("{ \(info) }", to: tvCatalog.appendingPathComponent("Contents.json"))

let brand = tvCatalog.appendingPathComponent("App Icon & Top Shelf Image.brandassets")
write(
    """
    {
      "assets" : [
        {
          "filename" : "App Icon - App Store.imagestack",
          "idiom" : "tv",
          "role" : "primary-app-icon",
          "size" : "1280x768"
        },
        {
          "filename" : "App Icon.imagestack",
          "idiom" : "tv",
          "role" : "primary-app-icon",
          "size" : "400x240"
        },
        {
          "filename" : "Top Shelf Image Wide.imageset",
          "idiom" : "tv",
          "role" : "top-shelf-image-wide",
          "size" : "2320x720"
        },
        {
          "filename" : "Top Shelf Image.imageset",
          "idiom" : "tv",
          "role" : "top-shelf-image",
          "size" : "1920x720"
        }
      ],
      \(info)
    }
    """,
    to: brand.appendingPathComponent("Contents.json")
)

let stackContents = """
{
  "layers" : [
    { "filename" : "Front.imagestacklayer" },
    { "filename" : "Middle.imagestacklayer" },
    { "filename" : "Back.imagestacklayer" }
  ],
  \(info)
}
"""

/// One image stack (Front/Middle/Back), each layer a Content.imageset with
/// the given pixel sizes as 1x (+ optional 2x).
func writeStack(named name: String, w: Int, h: Int, scales: [Int]) {
    let stack = brand.appendingPathComponent("\(name).imagestack")
    write(stackContents, to: stack.appendingPathComponent("Contents.json"))

    let renderers: [(String, (Int, Int) -> CGContext)] = [
        ("Front", renderFront),
        ("Middle", renderMiddle),
        ("Back", renderBack),
    ]
    for (layer, render) in renderers {
        let layerDir = stack.appendingPathComponent("\(layer).imagestacklayer")
        write("{ \(info) }", to: layerDir.appendingPathComponent("Contents.json"))
        let imageset = layerDir.appendingPathComponent("Content.imageset")
        var images: [String] = []
        for scale in scales {
            let filename = "\(layer)-\(w * scale)x\(h * scale).png"
            images.append(
                """
                {
                      "filename" : "\(filename)",
                      "idiom" : "tv",
                      "scale" : "\(scale)x"
                    }
                """
            )
            writePNG(render(w * scale, h * scale), to: imageset.appendingPathComponent(filename))
        }
        write(
            """
            {
              "images" : [
                \(images.joined(separator: ",\n    "))
              ],
              \(info)
            }
            """,
            to: imageset.appendingPathComponent("Contents.json")
        )
    }
}

writeStack(named: "App Icon", w: 400, h: 240, scales: [1, 2])
writeStack(named: "App Icon - App Store", w: 1280, h: 768, scales: [1])

func writeShelf(named name: String, w: Int, h: Int) {
    let imageset = brand.appendingPathComponent("\(name).imageset")
    var images: [String] = []
    for scale in [1, 2] {
        let filename = "shelf-\(w * scale)x\(h * scale).png"
        images.append(
            """
            {
                  "filename" : "\(filename)",
                  "idiom" : "tv",
                  "scale" : "\(scale)x"
                }
            """
        )
        writePNG(renderShelf(w * scale, h * scale), to: imageset.appendingPathComponent(filename))
    }
    write(
        """
        {
          "images" : [
            \(images.joined(separator: ",\n    "))
          ],
          \(info)
        }
        """,
        to: imageset.appendingPathComponent("Contents.json")
    )
}

writeShelf(named: "Top Shelf Image", w: 1920, h: 720)
writeShelf(named: "Top Shelf Image Wide", w: 2320, h: 720)

print("Done.")
