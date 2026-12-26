import CoreGraphics
import CryptoKit
import ImageIO
import QuickLook
import SwiftUI
import UniformTypeIdentifiers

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

/// An image of the draft, with a button that takes it out.
struct AttachmentThumbnail: View {
    let data: Data
    let remove: () -> Void
    @State private var image: CGImage?

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFill()
            } else {
                Color.secondary.opacity(0.16)
            }
        }
        .frame(width: 64, height: 64)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .accessibilityElement()
        .accessibilityLabel("Attached image")
        .overlay(alignment: .topTrailing) {
            Button(action: remove) {
                Image(systemName: "xmark.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, .black.opacity(0.6))
                    .frame(width: 32, height: 32, alignment: .topTrailing)
                    .padding(2)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove image")
        }
        .task {
            image = await Task.detached { ContentImage.thumbnail(from: data, longestSide: 256) }.value
        }
    }
}

private struct ContentImageView: View {
    let data: Data
    @State private var state = ThumbnailState.loading
    @State private var preview: URL?

    var body: some View {
        Group {
            switch state {
            case .image(let image):
                Button {
                    preview = ContentImage.temporaryFile(for: data)
                } label: {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 360, alignment: .leading)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Image")
                .quickLookPreview($preview)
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
    /// Decodes `data` with ImageIO, thumbnailed to at most `longestSide` pixels on
    /// the longer side. Nil when the bytes do not decode.
    static func thumbnail(from data: Data, longestSide: Int = 1080) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: longestSide,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// Quick Look shows files only. The name comes from the bytes, so looking at one
    /// image again reuses its file.
    static func temporaryFile(for data: Data) -> URL? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
            let type = (CGImageSourceGetType(source) as String?).flatMap({ UTType($0) }),
            let suffix = type.preferredFilenameExtension
        else { return nil }
        let name = SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
        let file = FileManager.default.temporaryDirectory.appending(path: "\(name).\(suffix)")
        do {
            try data.write(to: file, options: .atomic)
            return file
        } catch {
            return nil
        }
    }
}
