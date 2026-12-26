import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// An image waiting to be sent, already in a form every model accepts.
///
/// The original is always drawn again: a phone photo is HEIC, which the daemon
/// refuses, and it carries where it was taken, which must not leave the device.
public struct ImageAttachment: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let mediaType: String
    public let data: Data

    /// The daemon shrinks to 1568 pixels itself. A little more leaves it that choice
    /// without uploading a full camera photo.
    private static let longestSide = 2048
    private static let largestPNG = 4 << 20

    /// Nil when `original` is not an image that can be read.
    public init?(original: Data) {
        guard let source = CGImageSourceCreateWithData(original as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: Self.longestSide,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }

        // JPEG blurs the text of a screenshot, so only photos start as one.
        let type = (CGImageSourceGetType(source) as String?).flatMap { UTType($0) }
        let isPhoto = type == .jpeg || type == .heic || type == .heif
        if !isPhoto, let png = Self.encode(image, as: .png), png.count <= Self.largestPNG {
            self.init(mediaType: "image/png", data: png)
        } else if let jpeg = Self.encode(image, as: .jpeg) {
            self.init(mediaType: "image/jpeg", data: jpeg)
        } else {
            return nil
        }
    }

    private init(mediaType: String, data: Data) {
        self.id = UUID()
        self.mediaType = mediaType
        self.data = data
    }

    private static func encode(_ image: CGImage, as type: UTType) -> Data? {
        let data = NSMutableData()
        guard
            let destination = CGImageDestinationCreateWithData(
                data, type.identifier as CFString, 1, nil)
        else { return nil }
        let options = [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary
        CGImageDestinationAddImage(destination, image, options)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
