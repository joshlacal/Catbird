import BluemojiKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import Catbird

struct BluemojiUploadImageTests {
  private func sampleImage() throws -> Data {
    let context = try #require(
      CGContext(
        data: nil, width: 1024, height: 512, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.fill(CGRect(x: 16, y: 16, width: 128, height: 128))
    let bytes = NSMutableData()
    let output = try #require(CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil))
    let image = try #require(context.makeImage())
    CGImageDestinationAddImage(output, image, nil)
    try #require(CGImageDestinationFinalize(output))
    return bytes as Data
  }

  #if DEBUG && os(iOS)
    @Test("Only compare distinct sticker artwork when the post can accept a sticker")
    @MainActor
    func separateStickerArtwork() async throws {
      let catalog = BluemojiFixture.catalog()
      let items = try await catalog.search(query: "", allowAdult: false).items
      let smile = try #require(items.first { $0.name == ":smile:" })
      let wave = try #require(items.first { $0.name == ":wave:" })
      let sprout = try #require(items.first { $0.name == ":sprout:" })
      func compare(_ item: BluemojiItem, canAttach: Bool = true) -> Bool {
        let preview = BluemojiStickerPreview(ready: false, failed: false, retry: {}, receive: { _ in })
        return BluemojiPostOptions(item: item, allowsSticker: canAttach, preview: preview, select: { _ in })
          .comparesArtwork
      }
      #expect(compare(smile))
      #expect(!compare(smile, canAttach: false))
      #expect(!compare(wave))
      #expect(!compare(sprout))
      let inline = try await catalog.imageData(for: smile)
      let sticker = try await catalog.imageData(for: smile, sticker: true)
      #expect(inline != sticker)
    }

    @Test("Encrypted chat gets the transparent first frame of an animated Bluemoji")
    @MainActor
    func onlyPreviewedFrameIsAttached() async throws {
      let gif = try BluemojiFixture.animatedBubbles()
      let source = try #require(CGImageSourceCreateWithData(gif as CFData, nil))
      try #require(CGImageSourceGetCount(source) == 2)
      let second = try #require(CGImageSourceCreateImageAtIndex(source, 1, nil))
      let preview = try await BluemojiArtwork.shared.preview(gif)
      let expected = try pixels(preview.image)
      let other = try pixels(second)
      #expect(preview.animated)
      #expect(expected != other)
      #expect(expected[3] == 0)
      let attached = try await BluemojiArtwork.shared.attachment(preview)
      let prepared = try MLSImageSender.prepareImageForUpload(from: attached)
      #expect(prepared.contentType == "image/png")
      for payload in [attached, prepared.data] {
        let png = try #require(CGImageSourceCreateWithData(payload as CFData, nil))
        #expect(CGImageSourceGetType(png) as String? == UTType.png.identifier)
        #expect(CGImageSourceGetCount(png) == 1)
        let still = try #require(CGImageSourceCreateImageAtIndex(png, 0, nil))
        #expect(try pixels(still) == expected)
      }
    }

    private func pixels(_ image: CGImage) throws -> Data {
      var bytes = Data(count: image.width * image.height * 4)
      try bytes.withUnsafeMutableBytes { (pixels: UnsafeMutableRawBufferPointer) in
        let context = try #require(
          CGContext(
            data: pixels.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
      }
      return bytes
    }
  #endif

  @Test("Files and Photos use the same bounded thumbnail and retain the exact selected image")
  func matchingPreviews() async throws {
    let data = try sampleImage()
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).png")
    try data.write(to: file, options: .withoutOverwriting)
    let pickedFile = try await BluemojiUploadImage.open(file)
    let pickedPhoto = try await BluemojiUploadImage.preview(data)
    for image in [pickedFile, pickedPhoto] {
      #expect(image.data == data)
      #expect(image.thumbnail.width == 512)
      #expect(image.thumbnail.height == 256)
      #expect(image.thumbnail.alphaInfo != .none)
    }
  }

  @Test("The file picker cannot fetch a URL or treat a directory as an image")
  func onlyLocalFiles() async throws {
    let remote = try #require(URL(string: "https://example.invalid/image.png"))
    await #expect(throws: BluemojiError.self) { try await BluemojiUploadImage.open(remote) }
    await #expect(throws: BluemojiError.self) {
      try await BluemojiUploadImage.open(FileManager.default.temporaryDirectory)
    }
    await #expect(throws: BluemojiError.self) { try await BluemojiUploadImage.preview(Data([0, 1, 2])) }
  }

  @Test("A cancelled request never returns a stale thumbnail")
  func cancellation() async throws {
    let data = try sampleImage()
    let cancelled = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await BluemojiUploadImage.preview(data)
    }
    await #expect(throws: CancellationError.self) { try await cancelled.value }
  }

  @Test("Oversize images fail before the upload form can submit them")
  func oversizedFile() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).png")
    try Data().write(to: url, options: .withoutOverwriting)
    let handle = try FileHandle(forWritingTo: url)
    defer { try? handle.close() }
    try handle.truncate(atOffset: 32_000_001)
    do {
      _ = try await BluemojiUploadImage.open(url)
      Issue.record("The picker accepted a file beyond the catalog limit")
    } catch BluemojiError.tooLarge {
      // A sparse file exercises the size check without allocating a large buffer.
    }
  }
}
