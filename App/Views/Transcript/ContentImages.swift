import CoreGraphics
import ImageIO
import SwiftUI

/// The image blocks of a message or tool result, drawn from their bytes.
struct ContentImages: View {
    let images: [Data]

    var body: some View {
        if !images.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(images.enumerated()), id: \.offset) { _, data in
                    ContentImageView(data: data)
                }
            }
        }
    }
}

private enum ThumbnailState {
    case loading
    case image(CGImage)
    case failed
}

private struct ContentImageView: View {
    let data: Data
    @State private var state = ThumbnailState.loading

    var body: some View {
        Group {
            switch state {
            case .image(let image):
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFit()
                    .frame(maxHeight: 360, alignment: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            case .loading:
                placeholder(failed: false)
            case .failed:
                placeholder(failed: true)
            }
        }
        .task(id: data) {
            let decoded = await Task.detached(priority: .utility) {
                ContentImage.thumbnail(from: data)
            }.value
            state = decoded.map { .image($0) } ?? .failed
        }
    }

    private func placeholder(failed: Bool) -> some View {
        HStack(spacing: 6) {
            if failed {
                Image(systemName: "photo")
                Text("Image unavailable")
            } else {
                ProgressView()
                    .controlSize(.small)
                Text("Image")
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(Color.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [4]))
        )
        .accessibilityElement(children: .combine)
    }
}

enum ContentImage {
    /// Decodes `data` with ImageIO, thumbnailed to at most 1600 pixels on the
    /// longer side. Nil when the bytes do not decode.
    static func thumbnail(from data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 1600,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
