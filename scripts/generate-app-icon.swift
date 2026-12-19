// Renders the app icon PNGs into Rewind/Assets.xcassets/AppIcon.appiconset.
//
// Run `make icon`, which compiles this together with Rewind/RewindGlyph.swift.

import AppKit

func renderIcon(pixels: Int) -> Data {
    let size = CGFloat(pixels)
    let context = CGContext(
        data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    context.interpolationQuality = .high
    // Work in a 1024-unit canvas, the macOS icon grid
    context.scaleBy(x: size / 1024, y: size / 1024)

    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape = CGPath(roundedRect: tile, cornerWidth: 186, cornerHeight: 186, transform: nil)

    // Soft shadow under the tile
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -10), blur: 22, color: CGColor(gray: 0, alpha: 0.32))
    context.addPath(shape)
    context.setFillColor(CGColor(srgbRed: 0.93, green: 0.25, blue: 0.2, alpha: 1))
    context.fillPath()
    context.restoreGState()

    // Warm gradient
    context.saveGState()
    context.addPath(shape)
    context.clip()
    let colors = [
        CGColor(srgbRed: 1.00, green: 0.66, blue: 0.24, alpha: 1),
        CGColor(srgbRed: 0.98, green: 0.36, blue: 0.22, alpha: 1),
        CGColor(srgbRed: 0.86, green: 0.16, blue: 0.24, alpha: 1)
    ] as CFArray
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: colors, locations: [0, 0.55, 1])!
    context.drawLinearGradient(gradient, start: CGPoint(x: 512, y: tile.maxY), end: CGPoint(x: 512, y: tile.minY), options: [])

    // Gentle light from above
    let glow = CGGradient(
        colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
        colors: [CGColor(gray: 1, alpha: 0.22), CGColor(gray: 1, alpha: 0)] as CFArray,
        locations: [0, 1]
    )!
    context.drawRadialGradient(
        glow,
        startCenter: CGPoint(x: 512, y: tile.maxY), startRadius: 0,
        endCenter: CGPoint(x: 512, y: tile.maxY), endRadius: 620,
        options: []
    )
    context.restoreGState()

    // Hairline rim
    context.addPath(shape)
    context.setStrokeColor(CGColor(gray: 1, alpha: 0.18))
    context.setLineWidth(3)
    context.strokePath()

    // Glyph with a little depth
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -8), blur: 18, color: CGColor(srgbRed: 0.45, green: 0.05, blue: 0.08, alpha: 0.35))
    context.beginTransparencyLayer(auxiliaryInfo: nil)
    RewindGlyph.draw(
        in: tile.insetBy(dx: 128, dy: 128).offsetBy(dx: 0, dy: -24),
        context: context,
        color: CGColor(gray: 1, alpha: 1),
        center: .rewind
    )
    context.endTransparencyLayer()
    context.restoreGState()

    let rep = NSBitmapImageRep(cgImage: context.makeImage()!)
    return rep.representation(using: .png, properties: [:])!
}

@main
struct AppIconGenerator {
    static func main() throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1])
        let entries: [(points: Int, scale: Int)] = [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)]

        var images: [[String: String]] = []
        for entry in entries {
            let filename = "icon_\(entry.points)x\(entry.points)\(entry.scale == 2 ? "@2x" : "").png"
            try renderIcon(pixels: entry.points * entry.scale).write(to: directory.appendingPathComponent(filename))
            images.append([
                "filename": filename,
                "idiom": "mac",
                "scale": "\(entry.scale)x",
                "size": "\(entry.points)x\(entry.points)"
            ])
        }

        let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
        let json = try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
        try json.write(to: directory.appendingPathComponent("Contents.json"))
        print("Wrote \(entries.count) icons to \(directory.path)")
    }
}
