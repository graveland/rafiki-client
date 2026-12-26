import Foundation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
    import AppKit
#else
    import UIKit
#endif

/// Reads the bytes of images from the places a person can attach them from. An image that
/// cannot be read comes back as empty data, so the composer reports it instead of hiding it.
enum ImageSources {
    static func data(of items: [PhotosPickerItem]) async -> [Data] {
        var images: [Data] = []
        for item in items {
            images.append(((try? await item.loadTransferable(type: Data.self)) ?? nil) ?? Data())
        }
        return images
    }

    @concurrent static func data(of files: [URL]) async -> [Data] {
        files.map { file in
            let scoped = file.startAccessingSecurityScopedResource()
            defer { if scoped { file.stopAccessingSecurityScopedResource() } }
            return (try? Data(contentsOf: file)) ?? Data()
        }
    }

    /// Starts loading what was dropped. The providers are only good during the drop, so
    /// this must be called from it.
    static func load(_ providers: [NSItemProvider]) -> [AsyncStream<Data>] {
        providers.map { provider in
            AsyncStream { continuation in
                _ = provider.loadDataRepresentation(for: .image) { data, _ in
                    continuation.yield(data ?? Data())
                    continuation.finish()
                }
            }
        }
    }

    static func data(of loads: [AsyncStream<Data>]) async -> [Data] {
        var images: [Data] = []
        for load in loads {
            for await data in load { images.append(data) }
        }
        return images
    }

    /// The images on the clipboard, none when it holds text.
    @MainActor static func clipboard() -> [Data] {
        #if os(macOS)
            let pasteboard = NSPasteboard.general
            let files =
                pasteboard.readObjects(
                    forClasses: [NSURL.self],
                    options: [
                        .urlReadingFileURLsOnly: true,
                        .urlReadingContentsConformToTypes: [UTType.image.identifier],
                    ]) as? [URL] ?? []
            if !files.isEmpty {
                return files.map { (try? Data(contentsOf: $0)) ?? Data() }
            }
            // A copied file of another kind comes with the picture of its icon, and a
            // spreadsheet's cells with a picture of themselves.
            if pasteboard.availableType(from: [.string, .fileURL]) != nil { return [] }
            guard let type = pasteboard.availableType(from: [.png, .tiff]) else { return [] }
            return [pasteboard.data(forType: type) ?? Data()]
        #else
            let pasteboard = UIPasteboard.general
            guard pasteboard.hasImages else { return [] }
            return (pasteboard.types(forItemSet: nil) ?? []).enumerated().compactMap { index, types in
                guard
                    let type = types.first(where: { UTType($0)?.conforms(to: .image) == true })
                else { return nil }
                let item = IndexSet(integer: index)
                return pasteboard.data(forPasteboardType: type, inItemSet: item)?.first ?? Data()
            }
        #endif
    }
}
