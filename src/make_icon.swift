import AppKit
import CoreGraphics
import Foundation

// Renders a macOS Big Sur+ squircle app icon from nomd.png and writes a
// standard multi-resolution Apple .icns file directly (no iconutil needed).
guard CommandLine.arguments.count >= 3 else {
    fputs("Usage: make_icon <input.png> <output.icns> [preview_1024.png]\n", stderr)
    exit(1)
}

let inputURL = URL(fileURLWithPath: CommandLine.arguments[1])
let outputICNS = URL(fileURLWithPath: CommandLine.arguments[2])
let previewPNG = CommandLine.arguments.count >= 4 ? URL(fileURLWithPath: CommandLine.arguments[3]) : nil

guard let srcImage = NSImage(contentsOf: inputURL),
      let srcCG = srcImage.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
    fputs("Error: Could not load input image at \(inputURL.path)\n", stderr)
    exit(1)
}

let srgb = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

// Sample an interior background pixel (20, 20) so the squircle background
// seamlessly matches nomd.png with zero seam.
var bgR: CGFloat = 0.941
var bgG: CGFloat = 0.933
var bgB: CGFloat = 0.902
if let cornerCG = srcCG.cropping(to: CGRect(x: 20, y: 20, width: 1, height: 1)),
   let pixelCtx = CGContext(
       data: nil,
       width: 1,
       height: 1,
       bitsPerComponent: 8,
       bytesPerRow: 4,
       space: srgb,
       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
   ) {
    pixelCtx.draw(cornerCG, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    if let data = pixelCtx.data {
        let bytes = data.bindMemory(to: UInt8.self, capacity: 4)
        bgR = CGFloat(bytes[0]) / 255.0
        bgG = CGFloat(bytes[1]) / 255.0
        bgB = CGFloat(bytes[2]) / 255.0
    }
}

func renderMasterIcon(size: Int) -> CGImage {
    let s = CGFloat(size)
    guard let ctx = CGContext(
        data: nil,
        width: size,
        height: size,
        bitsPerComponent: 8,
        bytesPerRow: size * 4,
        space: srgb,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        fputs("Error: Could not create graphics context\n", stderr)
        exit(1)
    }

    ctx.interpolationQuality = .high
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)

    // Standard macOS icon geometry: 824x824 squircle centered in 1024x1024.
    let inset = s * (100.0 / 1024.0)
    let iconRect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let cornerRadius = s * (185.0 / 1024.0)
    let squirclePath = CGPath(roundedRect: iconRect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
    let bgColor = CGColor(colorSpace: srgb, components: [bgR, bgG, bgB, 1.0])!

    // Subtle macOS drop shadow.
    ctx.saveGState()
    ctx.setShadow(
        offset: CGSize(width: 0, height: -s * (14.0 / 1024.0)),
        blur: s * (28.0 / 1024.0),
        color: CGColor(colorSpace: srgb, components: [0, 0, 0, 0.24])!
    )
    ctx.addPath(squirclePath)
    ctx.setFillColor(bgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // Clip inside squircle and draw nomd.png seamlessly centered.
    ctx.saveGState()
    ctx.addPath(squirclePath)
    ctx.clip()

    ctx.setFillColor(bgColor)
    ctx.fill(iconRect)

    let srcW = CGFloat(srcCG.width)
    let srcH = CGFloat(srcCG.height)
    // Scale nomd.png to fill the squircle cleanly while keeping balanced margins.
    let scale = min(iconRect.width / srcW, iconRect.height / srcH) * 1.02
    let drawW = srcW * scale
    let drawH = srcH * scale
    let drawRect = CGRect(
        x: iconRect.midX - drawW / 2.0,
        y: iconRect.midY - drawH / 2.0,
        width: drawW,
        height: drawH
    )
    ctx.draw(srcCG, in: drawRect)
    ctx.restoreGState()

    // Subtle hairline border so the warm cream icon stays crisp on light wallpapers.
    ctx.saveGState()
    let lineW = max(1.0, s * (3.0 / 1024.0))
    let borderRect = iconRect.insetBy(dx: lineW / 2.0, dy: lineW / 2.0)
    let borderPath = CGPath(roundedRect: borderRect, cornerWidth: cornerRadius - lineW / 2.0, cornerHeight: cornerRadius - lineW / 2.0, transform: nil)
    ctx.addPath(borderPath)
    ctx.setStrokeColor(CGColor(colorSpace: srgb, components: [0, 0, 0, 0.10])!)
    ctx.setLineWidth(lineW)
    ctx.strokePath()
    ctx.restoreGState()

    guard let image = ctx.makeImage() else {
        fputs("Error: Could not render CGImage\n", stderr)
        exit(1)
    }
    return image
}

func pngData(for cgImage: CGImage) -> Data {
    let rep = NSBitmapImageRep(cgImage: cgImage)
    guard let data = rep.representation(using: .png, properties: [:]) else {
        fputs("Error: Could not encode PNG\n", stderr)
        exit(1)
    }
    return data
}

func resizedPNG(from master: CGImage, pixels: Int) -> Data {
    if master.width == pixels && master.height == pixels {
        return pngData(for: master)
    }
    guard let ctx = CGContext(
        data: nil,
        width: pixels,
        height: pixels,
        bitsPerComponent: 8,
        bytesPerRow: pixels * 4,
        space: srgb,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        fputs("Error: Could not create resize context\n", stderr)
        exit(1)
    }
    ctx.interpolationQuality = .high
    ctx.draw(master, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
    guard let scaled = ctx.makeImage() else {
        fputs("Error: Could not scale image\n", stderr)
        exit(1)
    }
    return pngData(for: scaled)
}

let master1024 = renderMasterIcon(size: 1024)

if let previewURL = previewPNG {
    try pngData(for: master1024).write(to: previewURL)
}

// Standard Apple ICNS PNG chunk types (modern macOS supports PNG in all of these).
let entries: [(String, Int)] = [
    ("icp4", 16),    // 16x16
    ("icp5", 32),    // 32x32
    ("ic11", 32),    // 16x16@2x
    ("icp6", 64),    // 64x64
    ("ic12", 64),    // 32x32@2x
    ("ic07", 128),   // 128x128
    ("ic13", 256),   // 128x128@2x
    ("ic08", 256),   // 256x256
    ("ic14", 512),   // 256x256@2x
    ("ic09", 512),   // 512x512
    ("ic10", 1024)   // 512x512@2x
]

var pngCache: [Int: Data] = [:]
var body = Data()

for (fourCC, px) in entries {
    let png = pngCache[px] ?? {
        let d = resizedPNG(from: master1024, pixels: px)
        pngCache[px] = d
        return d
    }()
    body.append(contentsOf: fourCC.utf8)
    var chunkLen = UInt32(8 + png.count).bigEndian
    withUnsafeBytes(of: &chunkLen) { body.append(contentsOf: $0) }
    body.append(png)
}

var icns = Data()
icns.append(contentsOf: "icns".utf8)
var totalLen = UInt32(8 + body.count).bigEndian
withUnsafeBytes(of: &totalLen) { icns.append(contentsOf: $0) }
icns.append(body)

do {
    try icns.write(to: outputICNS)
} catch {
    fputs("Error: Could not write ICNS to \(outputICNS.path): \(error)\n", stderr)
    exit(1)
}
