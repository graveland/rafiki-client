import CoreGraphics
import Foundation
import ImageIO
import RafikiSDK
import Testing
import UniformTypeIdentifiers

@testable import RafikiKit

private func picture(
    _ type: UTType, width: Int, height: Int, properties: [CFString: Any] = [:]
) throws -> Data {
    let context = try #require(
        CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let data = NSMutableData()
    let destination = try #require(
        CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try #require(context.makeImage()), properties as CFDictionary)
    #expect(CGImageDestinationFinalize(destination))
    return data as Data
}

private func properties(_ data: Data) throws -> [CFString: Any] {
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
}

@Suite struct ImageAttachmentTests {
    @Test func aScreenshotStaysPNG() throws {
        let image = try #require(
            ImageAttachment(original: picture(.png, width: 300, height: 200)))
        #expect(image.mediaType == "image/png")
        #expect(try properties(image.data)[kCGImagePropertyPixelWidth] as? Int == 300)
    }

    @Test func aPhonePhotoBecomesASmallerJPEG() throws {
        let image = try #require(
            ImageAttachment(original: picture(.heic, width: 4032, height: 3024)))
        #expect(image.mediaType == "image/jpeg")
        let result = try properties(image.data)
        #expect(result[kCGImagePropertyPixelWidth] as? Int == 2048)
        #expect(result[kCGImagePropertyPixelHeight] as? Int == 1536)
    }

    @Test func theLocationIsRemovedAndTheRotationApplied() throws {
        let original = try picture(
            .jpeg, width: 400, height: 200,
            properties: [
                kCGImagePropertyOrientation: 6,
                kCGImagePropertyGPSDictionary: [
                    kCGImagePropertyGPSLatitude: 51.0, kCGImagePropertyGPSLatitudeRef: "N",
                ],
            ])
        #expect(try properties(original)[kCGImagePropertyGPSDictionary] != nil)
        let image = try #require(ImageAttachment(original: original))
        let result = try properties(image.data)
        #expect(result[kCGImagePropertyGPSDictionary] == nil)
        #expect(result[kCGImagePropertyPixelWidth] as? Int == 200)
        #expect(result[kCGImagePropertyPixelHeight] as? Int == 400)
    }

    @Test func otherBytesAreRefused() {
        #expect(ImageAttachment(original: Data("not an image".utf8)) == nil)
    }
}

@MainActor
@Suite struct ComposerImageTests {
    private func sends(_ server: StubServer) throws -> [Rafiki_V1_SendRequest] {
        try server.requests.filter { $0.method == "Send" }
            .map { try $0.message(Rafiki_V1_SendRequest.self) }
    }

    private func composer(_ server: StubServer) throws -> Composer {
        Composer(client: try RafikiClient(baseURL: server.url, token: "t"), childID: "c1")
    }

    @Test func imagesGoBeforeTheText() async throws {
        let server = try await StubServer { _ in try .unary(Rafiki_V1_SendResponse()) }
        let composer = try composer(server)
        await composer.attach([
            try picture(.png, width: 10, height: 10), try picture(.jpeg, width: 20, height: 20),
        ])
        composer.text = "what is this"
        await composer.submit(.send)
        let request = try #require(try sends(server).first)
        #expect(request.blocks.map(\.index) == [0, 1, 2])
        #expect(request.blocks[0].image.mediaType == "image/png")
        #expect(request.blocks[1].image.mediaType == "image/jpeg")
        #expect(request.blocks[2].text.text == "what is this")
        #expect(composer.attachments.isEmpty)
        #expect(composer.text.isEmpty)
    }

    @Test func anImageIsEnough() async throws {
        let server = try await StubServer { _ in try .unary(Rafiki_V1_SendResponse()) }
        let composer = try composer(server)
        #expect(!composer.canSend)
        await composer.attach([try picture(.png, width: 10, height: 10)])
        composer.text = " \n"
        #expect(composer.canSend)
        await composer.submit(.send)
        let request = try #require(try sends(server).first)
        #expect(request.blocks.count == 1)
        #expect(!request.blocks[0].image.data.isEmpty)
    }

    @Test func aFailedSendKeepsTheImages() async throws {
        let server = try await StubServer { _ in try .error(400, code: "invalid_argument") }
        let composer = try composer(server)
        await composer.attach([try picture(.png, width: 10, height: 10)])
        await composer.submit(.send)
        #expect(composer.outgoing.map(\.state) == [.failed("invalid_argument")])
        #expect(composer.attachments.isEmpty)
        composer.edit(composer.outgoing[0].id)
        #expect(composer.attachments.count == 1)
        await composer.submit(.send)
        let row = DeliveredRow(id: "m1", isUser: true, text: "", hasImages: true)
        composer.rowsChanged([row])
        #expect(composer.outgoing.isEmpty)
    }

    @Test func anUnreadableImageIsReportedAndTheRestKept() async throws {
        let server = try await StubServer { _ in try .unary(Rafiki_V1_SendResponse()) }
        let composer = try composer(server)
        await composer.attach([Data("x".utf8), try picture(.png, width: 10, height: 10)])
        #expect(composer.attachments.count == 1)
        #expect(composer.error == "Some images could not be read.")
        composer.removeAttachment(composer.attachments[0].id)
        #expect(!composer.canSend)
    }
}
