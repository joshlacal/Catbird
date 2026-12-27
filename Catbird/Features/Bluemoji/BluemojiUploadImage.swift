import BluemojiKit
import CoreTransferable
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A local preview and the exact bytes BluemojiKit will convert to PNG when the user confirms.
struct BluemojiUploadImage: Sendable, Transferable {
  let data: Data
  let thumbnail: CGImage
  private static let byteLimit = 32_000_000

  // Read the provider's file inside the transfer callback, while it is valid.
  // This bounds Photos imports just like imports from Files.
  static var transferRepresentation: some TransferRepresentation {
    FileRepresentation(importedContentType: .image) { received in
      try await Self.open(received.file)
    }
  }

  @concurrent
  static func open(_ url: URL) async throws -> Self {
    guard url.isFileURL else { throw BluemojiError.invalidImage }
    try Task.checkCancellation()
    let accessed = url.startAccessingSecurityScopedResource()
    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
    let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
    guard info.isRegularFile == true else { throw BluemojiError.invalidImage }
    guard (info.fileSize ?? 0) <= byteLimit else { throw BluemojiError.tooLarge }

    // A provider can report an unknown or outdated size. Bound the read too.
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    var bytes = Data()
    while true {
      try Task.checkCancellation()
      let chunk = min(256 * 1024, byteLimit + 1 - bytes.count)
      guard let part = try file.read(upToCount: chunk), !part.isEmpty else { break }
      bytes.append(part)
      guard bytes.count <= byteLimit else { throw BluemojiError.tooLarge }
    }
    return try Self(decoding: bytes)
  }

  @concurrent
  static func preview(_ data: Data) async throws -> Self {
    try Self(decoding: data)
  }

  private init(decoding bytes: Data) throws {
    try Task.checkCancellation()
    guard bytes.count <= Self.byteLimit else { throw BluemojiError.tooLarge }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: 512,
      kCGImageSourceShouldCacheImmediately: true
    ]
    guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    else { throw BluemojiError.invalidImage }
    try Task.checkCancellation()
    data = bytes
    thumbnail = image
  }
}
