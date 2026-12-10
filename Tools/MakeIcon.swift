// Erzeugt Resources/AppIcon.icns für RepoCheck.
//
//   swiftc -O Tools/MakeIcon.swift -o build/make-icon
//   ./build/make-icon Resources/AppIcon.icns

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

let canvas: CGFloat = 1024
let rgb = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, alpha: CGFloat = 1) -> CGColor {
    CGColor(
        srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
        green: CGFloat((hex >> 8) & 0xFF) / 255,
        blue: CGFloat(hex & 0xFF) / 255,
        alpha: alpha
    )
}

func gradient(_ start: CGColor, _ end: CGColor) -> CGGradient {
    CGGradient(colorsSpace: rgb, colors: [start, end] as CFArray, locations: [0, 1])!
}

func circle(at center: CGPoint, radius: CGFloat) -> CGRect {
    CGRect(
        x: center.x - radius, y: center.y - radius,
        width: radius * 2, height: radius * 2
    )
}

func drawIcon(_ ctx: CGContext) {
    // 848 pt Körper mit 190 pt Radius, wie das Big-Sur-Raster.
    let body = CGRect(x: 88, y: 88, width: 848, height: 848)
    let bodyPath = CGPath(roundedRect: body, cornerWidth: 190, cornerHeight: 190, transform: nil)

    ctx.saveGState()
    ctx.addPath(bodyPath)
    ctx.clip()

    ctx.drawLinearGradient(
        gradient(color(0x1C2742), color(0x0A0E16)),
        start: CGPoint(x: 180, y: 960),
        end: CGPoint(x: 840, y: 60),
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
    )

    // Weiches Licht oben links.
    ctx.drawRadialGradient(
        gradient(color(0x4C7DFF, alpha: 0.22), color(0x4C7DFF, alpha: 0)),
        startCenter: CGPoint(x: 330, y: 860), startRadius: 0,
        endCenter: CGPoint(x: 330, y: 860), endRadius: 620,
        options: []
    )

    // Helle Kante; die äußere Hälfte schneidet der Clip ab.
    ctx.beginPath()
    ctx.addPath(bodyPath)
    ctx.setStrokeColor(color(0xFFFFFF, alpha: 0.10))
    ctx.setLineWidth(12)
    ctx.strokePath()
    ctx.restoreGState()

    // Zwei Knoten, verbunden wie ein Pull-Request-Graph: links offen, rechts bereit.
    let left = CGPoint(x: 352, y: 588)
    let right = CGPoint(x: 672, y: 588)
    let low: CGFloat = 360
    let green = color(0x35C759)
    let ink = color(0xF2F5FF)

    ctx.drawRadialGradient(
        gradient(color(0x35C759, alpha: 0.35), color(0x35C759, alpha: 0)),
        startCenter: right, startRadius: 40,
        endCenter: right, endRadius: 210,
        options: []
    )

    ctx.setStrokeColor(ink)
    ctx.setLineWidth(34)
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.move(to: left)
    ctx.addLine(to: CGPoint(x: left.x, y: low))
    ctx.addLine(to: CGPoint(x: right.x, y: low))
    ctx.addLine(to: right)
    ctx.strokePath()

    ctx.setFillColor(ink)
    ctx.fillEllipse(in: circle(at: left, radius: 38))

    ctx.setFillColor(green)
    ctx.fillEllipse(in: circle(at: right, radius: 100))

    ctx.setStrokeColor(color(0xFFFFFF))
    ctx.setLineWidth(24)
    ctx.move(to: CGPoint(x: right.x - 46, y: right.y + 2))
    ctx.addLine(to: CGPoint(x: right.x - 12, y: right.y - 32))
    ctx.addLine(to: CGPoint(x: right.x + 50, y: right.y + 36))
    ctx.strokePath()
}

func render(pixels: Int) -> CGImage {
    let ctx = CGContext(
        data: nil,
        width: pixels,
        height: pixels,
        bitsPerComponent: 8,
        bytesPerRow: 0,
        space: rgb,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.scaleBy(x: CGFloat(pixels) / canvas, y: CGFloat(pixels) / canvas)
    drawIcon(ctx)
    return ctx.makeImage()!
}

func writePNG(_ image: CGImage, to url: URL) {
    guard let destination = CGImageDestinationCreateWithURL(
        url as CFURL,
        UTType.png.identifier as CFString,
        1,
        nil
    ) else { fatalError("Kann \(url.path) nicht schreiben") }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else {
        fatalError("Kann \(url.path) nicht schreiben")
    }
}

let variants: [(name: String, pixels: Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

let output = URL(
    fileURLWithPath: CommandLine.arguments.count > 1
        ? CommandLine.arguments[1]
        : "Resources/AppIcon.icns"
)
let iconset = URL(fileURLWithPath: NSTemporaryDirectory())
    .appendingPathComponent("RepoCheck.iconset")
let files = FileManager.default

try? files.removeItem(at: iconset)
try files.createDirectory(at: iconset, withIntermediateDirectories: true)
for variant in variants {
    writePNG(render(pixels: variant.pixels), to: iconset.appendingPathComponent(variant.name))
}
try files.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)

let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", output.path]
try iconutil.run()
iconutil.waitUntilExit()
try? files.removeItem(at: iconset)

guard iconutil.terminationStatus == 0 else { fatalError("iconutil fehlgeschlagen") }
print("==> Icon: \(output.path)")
