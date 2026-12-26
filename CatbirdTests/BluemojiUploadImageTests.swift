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
