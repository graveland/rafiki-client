// Draws the app icon: a speech bubble holding a small agent tree.
// Usage: swift scripts/icon.swift <AppIcon.appiconset>
import AppKit

let output = URL(fileURLWithPath: CommandLine.arguments[1])

func color(_ hex: Int) -> CGColor {
    CGColor(
        srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255,
        blue: CGFloat(hex & 255) / 255, alpha: 1)
}

/// iOS masks the icon itself and refuses transparency. macOS draws the file as it is.
func draw(size: Int, mac: Bool) throws {
    let context = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpace(name: CGColorSpace.sRGB)!,
        bitmapInfo: (mac ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue)!
    context.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
    if mac {
        context.translateBy(x: 100, y: 100)
        context.scaleBy(x: 824.0 / 1024, y: 824.0 / 1024)
        context.addPath(
            CGPath(
                roundedRect: CGRect(x: 0, y: 0, width: 1024, height: 1024), cornerWidth: 230,
                cornerHeight: 230, transform: nil))
        context.clip()
    }
    let gradient = CGGradient(
        colorsSpace: nil, colors: [color(0x0F766E), color(0x1E3A8A)] as CFArray, locations: [0, 1])!
    context.drawLinearGradient(
        gradient, start: CGPoint(x: 0, y: 1024), end: CGPoint(x: 1024, y: 0), options: [])

    context.setFillColor(color(0xFFFFFF))
    context.addPath(
        CGPath(
            roundedRect: CGRect(x: 182, y: 292, width: 660, height: 540), cornerWidth: 150,
            cornerHeight: 150, transform: nil))
    context.fillPath()
    context.move(to: CGPoint(x: 300, y: 330))
    context.addLine(to: CGPoint(x: 290, y: 178))
    context.addLine(to: CGPoint(x: 480, y: 300))
    context.closePath()
    context.fillPath()

    let root = CGPoint(x: 512, y: 688)
    let leaves = [CGPoint(x: 352, y: 446), CGPoint(x: 512, y: 446), CGPoint(x: 672, y: 446)]
    context.setStrokeColor(color(0x1E3A8A))
    context.setLineWidth(34)
    for leaf in leaves {
        context.move(to: root)
        context.addLine(to: leaf)
    }
    context.strokePath()
    func dot(_ center: CGPoint, _ radius: CGFloat, _ fill: Int) {
        context.setFillColor(color(fill))
        context.fillEllipse(
            in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }
    dot(root, 74, 0x1E3A8A)
    dot(leaves[0], 56, 0x0F766E)
    dot(leaves[1], 56, 0xF59E0B)
    dot(leaves[2], 56, 0x0F766E)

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
