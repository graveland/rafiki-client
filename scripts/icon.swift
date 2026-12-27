// Renders the app icon from scripts/icon/app.svg, an acacia whose trunk forks into three crowns.
// Usage: swift scripts/icon.swift <AppIcon.appiconset>
import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1])
let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appending(path: "icon")

/// iOS masks the icon itself and refuses transparency. macOS draws the file as it is.
func draw(size: Int, mac: Bool) throws {
    let context = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: (mac ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue)!
    context.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
    let canvas = CGRect(x: 0, y: 0, width: 1024, height: 1024)
    if mac {
        context.translateBy(x: 100, y: 100)
        context.scaleBy(x: 824.0 / 1024, y: 824.0 / 1024)
        context.addPath(CGPath(roundedRect: canvas, cornerWidth: 230, cornerHeight: 230, transform: nil))
        context.clip()
    }
    // The sun would hide the branches in so few pixels.
    let source = sources.appending(path: size <= 32 ? "app-small.svg" : "app.svg")
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    NSImage(contentsOf: source)!.draw(in: canvas)

    let image = NSBitmapImageRep(cgImage: context.makeImage()!)
    let name = mac ? "mac-\(size).png" : "ios-\(size).png"
    try image.representation(using: .png, properties: [:])!.write(to: output.appending(path: name))
}

try draw(size: 1024, mac: false)
var images: [[String: String]] = [
    ["filename": "ios-1024.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"]
]
for size in [16, 32, 64, 128, 256, 512, 1024] { try draw(size: size, mac: true) }
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        images.append([
            "filename": "mac-\(points * scale).png", "idiom": "mac", "scale": "\(scale)x",
            "size": "\(points)x\(points)",
        ])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: output.appending(path: "Contents.json"))
