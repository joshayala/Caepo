import AppKit
import CoreGraphics
import Foundation

// Renders the exact vector geometry and gradients from Assets/AppIcon.svg into crisp PNGs
// and packages a spec-compliant macOS Assets/AppIcon.icns directly from PNG chunks.
// Pure AppKit/CoreGraphics — zero external dependencies.

func drawLogo(in ctx: CGContext, size: CGFloat, scaleInset: CGFloat, includeBackground: Bool, includeShadow: Bool, monochrome: Bool) {
    ctx.saveGState()
    ctx.clear(CGRect(x: 0, y: 0, width: size, height: size))
    ctx.interpolationQuality = .high
    ctx.setShouldAntialias(true)
    ctx.setAllowsAntialiasing(true)

    let canvasSize = size * scaleInset
    let origin = (size - canvasSize) * 0.5
    let s = canvasSize / 1024.0

    // Flip to SVG top-down coordinate space for exact geometry match with caepo-icon.svg.
    ctx.translateBy(x: origin, y: origin + canvasSize)
    ctx.scaleBy(x: s, y: -s)

    let colorSpace = CGColorSpaceCreateDeviceRGB()

    if includeBackground {
        let bgPath = CGPath(roundedRect: CGRect(x: 0, y: 0, width: 1024, height: 1024),
                            cornerWidth: 218,
                            cornerHeight: 218,
                            transform: nil)
        if includeShadow {
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: 0, height: -10 * s),
                          blur: 28 * s,
                          color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.35))
            ctx.addPath(bgPath)
            ctx.setFillColor(CGColor(red: 0.03, green: 0.05, blue: 0.12, alpha: 1.0))
            ctx.fillPath()
            ctx.restoreGState()
        }

        ctx.saveGState()
        ctx.addPath(bgPath)
        ctx.clip()

        let bgColors = [
            CGColor(red: 0x17 / 255.0, green: 0x2b / 255.0, blue: 0x50 / 255.0, alpha: 1.0),
            CGColor(red: 0x08 / 255.0, green: 0x0d / 255.0, blue: 0x20 / 255.0, alpha: 1.0),
            CGColor(red: 0x02 / 255.0, green: 0x06 / 255.0, blue: 0x17 / 255.0, alpha: 1.0),
        ] as CFArray
        let bgLocations: [CGFloat] = [0.0, 0.48, 1.0]
        if let bgGrad = CGGradient(colorsSpace: colorSpace, colors: bgColors, locations: bgLocations) {
            ctx.drawLinearGradient(bgGrad,
                                   start: CGPoint(x: 0, y: 0),
                                   end: CGPoint(x: 1024, y: 1024),
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        }
        ctx.restoreGState()
    }

    // Optically center the two arrows when standalone for the menu bar.
    if !includeBackground {
        ctx.translateBy(x: 0, y: 18)
    }

    // Exact path from caepo-icon.svg: UP arrow
    let upPath = CGMutablePath()
    upPath.move(to: CGPoint(x: 315, y: 438))
    upPath.addQuadCurve(to: CGPoint(x: 311, y: 422), control: CGPoint(x: 300, y: 438))
    upPath.addLine(to: CGPoint(x: 489, y: 244))
    upPath.addQuadCurve(to: CGPoint(x: 535, y: 244), control: CGPoint(x: 512, y: 221))
    upPath.addLine(to: CGPoint(x: 713, y: 422))
    upPath.addQuadCurve(to: CGPoint(x: 709, y: 438), control: CGPoint(x: 728, y: 438))
    upPath.closeSubpath()

    // Exact path from caepo-icon.svg: DOWN arrow
    let downPath = CGMutablePath()
    downPath.move(to: CGPoint(x: 315, y: 550))
    downPath.addQuadCurve(to: CGPoint(x: 311, y: 566), control: CGPoint(x: 300, y: 550))
    downPath.addLine(to: CGPoint(x: 489, y: 744))
    downPath.addQuadCurve(to: CGPoint(x: 535, y: 744), control: CGPoint(x: 512, y: 767))
    downPath.addLine(to: CGPoint(x: 713, y: 566))
    downPath.addQuadCurve(to: CGPoint(x: 709, y: 550), control: CGPoint(x: 728, y: 550))
    downPath.closeSubpath()

    if monochrome {
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        ctx.addPath(upPath)
        ctx.fillPath()
        ctx.addPath(downPath)
        ctx.fillPath()
    } else {
        // Up gradient: #39d0f5 -> #2585f5 -> #5235ee along (0,0)->(1,0.2) of path bbox
        ctx.saveGState()
        ctx.addPath(upPath)
        ctx.clip()
        let upBBox = upPath.boundingBox
        let upColors = [
            CGColor(red: 0x39 / 255.0, green: 0xd0 / 255.0, blue: 0xf5 / 255.0, alpha: 1.0),
            CGColor(red: 0x25 / 255.0, green: 0x85 / 255.0, blue: 0xf5 / 255.0, alpha: 1.0),
            CGColor(red: 0x52 / 255.0, green: 0x35 / 255.0, blue: 0xee / 255.0, alpha: 1.0),
        ] as CFArray
        let upLocations: [CGFloat] = [0.0, 0.55, 1.0]
        if let upGrad = CGGradient(colorsSpace: colorSpace, colors: upColors, locations: upLocations) {
            ctx.drawLinearGradient(
                upGrad,
                start: CGPoint(x: upBBox.minX, y: upBBox.minY),
                end: CGPoint(x: upBBox.maxX, y: upBBox.minY + upBBox.height * 0.2),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }
        ctx.restoreGState()

        // Down gradient: #778bff -> #9a39f4 -> #c321e9 along (0,0)->(1,0.15) of path bbox
        ctx.saveGState()
        ctx.addPath(downPath)
        ctx.clip()
        let downBBox = downPath.boundingBox
        let downColors = [
            CGColor(red: 0x77 / 255.0, green: 0x8b / 255.0, blue: 0xff / 255.0, alpha: 1.0),
            CGColor(red: 0x9a / 255.0, green: 0x39 / 255.0, blue: 0xf4 / 255.0, alpha: 1.0),
            CGColor(red: 0xc3 / 255.0, green: 0x21 / 255.0, blue: 0xe9 / 255.0, alpha: 1.0),
        ] as CFArray
        let downLocations: [CGFloat] = [0.0, 0.52, 1.0]
        if let downGrad = CGGradient(colorsSpace: colorSpace, colors: downColors, locations: downLocations) {
            ctx.drawLinearGradient(
                downGrad,
                start: CGPoint(x: downBBox.minX, y: downBBox.minY),
                end: CGPoint(x: downBBox.maxX, y: downBBox.minY + downBBox.height * 0.15),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }
        ctx.restoreGState()
    }

    ctx.restoreGState()
}

func renderPNGData(pixels: Int, scaleInset: CGFloat, includeBackground: Bool, includeShadow: Bool, monochrome: Bool) throws -> Data {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixels,
        pixelsHigh: pixels,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .calibratedRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        throw NSError(domain: "CaepoIcon", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate bitmap"])
    }

    NSGraphicsContext.saveGraphicsState()
    guard let nsCtx = NSGraphicsContext(bitmapImageRep: rep) else {
        throw NSError(domain: "CaepoIcon", code: 2, userInfo: [NSLocalizedDescriptionKey: "Failed to create graphics context"])
    }
    NSGraphicsContext.current = nsCtx
    drawLogo(in: nsCtx.cgContext,
             size: CGFloat(pixels),
             scaleInset: scaleInset,
             includeBackground: includeBackground,
             includeShadow: includeShadow,
             monochrome: monochrome)
    NSGraphicsContext.restoreGraphicsState()

    guard let png = rep.representation(using: .png, properties: [:]) else {
        throw NSError(domain: "CaepoIcon", code: 3, userInfo: [NSLocalizedDescriptionKey: "Failed to encode PNG"])
    }
    return png
}

func appendUInt32BE(_ data: inout Data, _ value: UInt32) {
    var be = value.bigEndian
    withUnsafeBytes(of: &be) { data.append(contentsOf: $0) }
}

func writeICNS(entries: [(type: String, png: Data)], to url: URL) throws {
    var body = Data()
    for entry in entries {
        precondition(entry.type.utf8.count == 4)
        body.append(contentsOf: entry.type.utf8)
        appendUInt32BE(&body, UInt32(8 + entry.png.count))
        body.append(entry.png)
    }

    var file = Data()
    file.append(contentsOf: "icns".utf8)
    appendUInt32BE(&file, UInt32(8 + body.count))
    file.append(body)
    try file.write(to: url, options: .atomic)
}

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let assetsDir = root.appendingPathComponent("Assets", isDirectory: true)
try FileManager.default.createDirectory(at: assetsDir, withIntermediateDirectories: true)

// Clean up any leftover iconset folder.
try? FileManager.default.removeItem(at: assetsDir.appendingPathComponent("AppIcon.iconset"))

// 1. Full-bleed crisp 512x512 AppIcon.png for SwiftUI header (no shadow clipping).
let uiLogo = try renderPNGData(pixels: 512, scaleInset: 1.0, includeBackground: true, includeShadow: false, monochrome: false)
try uiLogo.write(to: assetsDir.appendingPathComponent("AppIcon.png"), options: .atomic)

// 2. Monochrome menu bar template icons (18x18 @1x, 36x36 @2x).
let mb1x = try renderPNGData(pixels: 18, scaleInset: 1.52, includeBackground: false, includeShadow: false, monochrome: true)
try mb1x.write(to: assetsDir.appendingPathComponent("MenuBarIcon.png"), options: .atomic)

let mb2x = try renderPNGData(pixels: 36, scaleInset: 1.52, includeBackground: false, includeShadow: false, monochrome: true)
try mb2x.write(to: assetsDir.appendingPathComponent("MenuBarIcon@2x.png"), options: .atomic)

// 3. Build macOS AppIcon.icns directly from all standard PNG icon types.
let icnsSpecs: [(String, Int, CGFloat)] = [
    ("icp4", 16, 0.92),   // 16x16
    ("ic11", 32, 0.90),   // 16x16@2x
    ("icp5", 32, 0.90),   // 32x32
    ("ic12", 64, 0.86),   // 32x32@2x
    ("ic07", 128, 0.82),  // 128x128
    ("ic13", 256, 0.82),  // 128x128@2x
    ("ic08", 256, 0.82),  // 256x256
    ("ic14", 512, 0.82),  // 256x256@2x
    ("ic09", 512, 0.82),  // 512x512
    ("ic10", 1024, 0.82), // 512x512@2x
]

var icnsEntries: [(String, Data)] = []
for (tag, px, inset) in icnsSpecs {
    let png = try renderPNGData(pixels: px, scaleInset: inset, includeBackground: true, includeShadow: px >= 64, monochrome: false)
    icnsEntries.append((tag, png))
}
try writeICNS(entries: icnsEntries, to: assetsDir.appendingPathComponent("AppIcon.icns"))

print("Generated Assets/AppIcon.icns, Assets/AppIcon.png, Assets/MenuBarIcon.png, Assets/MenuBarIcon@2x.png")
