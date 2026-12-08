import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
guard FileManager.default.fileExists(atPath: root.appendingPathComponent("Package.swift").path) else {
    fatalError("Run this script from the Liuyin project root.")
}
let assets = root.appendingPathComponent("Sources/BiliAudio/Assets.xcassets")
let appIcon = assets.appendingPathComponent("AppIcon.appiconset")
let iconset = root.appendingPathComponent("build/AppIcon.iconset")
for directory in [appIcon, iconset] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }

func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
}

func gradient(_ colors: [CGColor], _ locations: [CGFloat]) -> CGGradient {
    CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!, colors: colors as CFArray, locations: locations)!
}

func artwork(mac: Bool) -> CGImage {
    let context = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: mac ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue)!
    if mac {
        let bounds = CGRect(x: 100, y: 100, width: 824, height: 824)
        let shape = CGPath(roundedRect: bounds, cornerWidth: 185, cornerHeight: 185, transform: nil)
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -15), blur: 28, color: color(0.2, 0.02, 0.07, 0.32))
        context.setFillColor(color(0.7, 0.1, 0.25)); context.addPath(shape); context.fillPath()
        context.restoreGState()
        context.addPath(shape); context.clip()
        context.translateBy(x: 100, y: 100); context.scaleBy(x: 824 / 1024, y: 824 / 1024)
    }
    context.drawLinearGradient(gradient([color(1, 0.38, 0.43), color(0.89, 0.13, 0.34), color(0.48, 0.07, 0.26)], [0, 0.52, 1]),
                               start: CGPoint(x: 100, y: 1024), end: CGPoint(x: 940, y: 0), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    context.drawRadialGradient(gradient([color(1, 0.83, 0.77, 0.25), color(1, 1, 1, 0)], [0, 1]),
                               startCenter: CGPoint(x: 220, y: 940), startRadius: 0, endCenter: CGPoint(x: 220, y: 940), endRadius: 840, options: [])

    let orb = CGRect(x: 196, y: 196, width: 632, height: 632)
    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -20), blur: 44, color: color(0.25, 0, 0.1, 0.22))
    context.setFillColor(color(1, 1, 1, 0.10)); context.fillEllipse(in: orb)
    context.restoreGState()
    context.saveGState()
    context.addEllipse(in: orb); context.clip()
    context.drawLinearGradient(gradient([color(1, 1, 1, 0.24), color(1, 1, 1, 0.025), color(1, 0.67, 0.78, 0.15)], [0, 0.6, 1]),
                               start: CGPoint(x: 320, y: 830), end: CGPoint(x: 670, y: 196), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    context.restoreGState()
    context.setLineWidth(3); context.setStrokeColor(color(1, 0.89, 0.92, 0.28)); context.strokeEllipse(in: orb.insetBy(dx: 1.5, dy: 1.5))

    context.saveGState()
    context.setShadow(offset: CGSize(width: 0, height: -5), blur: 12, color: color(0.25, 0.01, 0.08, 0.17))
    context.setFillColor(color(1, 0.98, 0.97))
    for (x, height) in [(CGFloat(300), CGFloat(124)), (372, 268), (444, 188)] {
        let bar = CGRect(x: x, y: 512 - height / 2, width: 46, height: height)
        context.addPath(CGPath(roundedRect: bar, cornerWidth: 23, cornerHeight: 23, transform: nil)); context.fillPath()
    }
    let play = CGMutablePath()
    play.move(to: CGPoint(x: 585, y: 404))
    play.addQuadCurve(to: CGPoint(x: 560, y: 420), control: CGPoint(x: 560, y: 389))
    play.addLine(to: CGPoint(x: 560, y: 604))
    play.addQuadCurve(to: CGPoint(x: 585, y: 620), control: CGPoint(x: 560, y: 635))
    play.addLine(to: CGPoint(x: 742, y: 528))
    play.addQuadCurve(to: CGPoint(x: 742, y: 496), control: CGPoint(x: 769, y: 512))
    play.closeSubpath(); context.addPath(play); context.fillPath()
    context.restoreGState()
    return context.makeImage()!
}

func write(_ image: CGImage, size: Int, to url: URL) throws {
    let alpha = image.alphaInfo == .noneSkipLast ? CGImageAlphaInfo.noneSkipLast : .premultipliedLast
    let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: alpha.rawValue)!
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
    let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
    let source = CGImageSourceCreateWithURL(url as CFURL, nil)!
    let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil)! as NSDictionary
    precondition(properties[kCGImagePropertyPixelWidth] as? Int == size && properties[kCGImagePropertyPixelHeight] as? Int == size)
    if alpha == .noneSkipLast { precondition(properties[kCGImagePropertyHasAlpha] as? Bool != true) }
}

let iosImage = artwork(mac: false)
let macImage = artwork(mac: true)
try write(iosImage, size: 1024, to: appIcon.appendingPathComponent("AppIcon-ios.png"))
var entries: [[String: String]] = [["filename": "AppIcon-ios.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"]]
for size in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let filename = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
        try write(macImage, size: size * scale, to: appIcon.appendingPathComponent(filename))
        let target = iconset.appendingPathComponent(filename)
        if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
        try FileManager.default.copyItem(at: appIcon.appendingPathComponent(filename), to: target)
        entries.append(["filename": filename, "idiom": "mac", "size": "\(size)x\(size)", "scale": "\(scale)x"])
    }
}
let info: [String: Any] = ["version": 1, "author": "jake"]
try JSONSerialization.data(withJSONObject: ["images": entries, "info": info], options: [.prettyPrinted, .sortedKeys]).write(to: appIcon.appendingPathComponent("Contents.json"))
try JSONSerialization.data(withJSONObject: ["info": info], options: [.prettyPrinted, .sortedKeys]).write(to: assets.appendingPathComponent("Contents.json"))
print("Generated and verified 11 app icon PNGs; iPhone artwork is opaque.")
