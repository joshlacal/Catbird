import Foundation
import UniformTypeIdentifiers

/// UIKit media input shares the upload path used by ordinary pasted/dropped images.
enum ComposerImageInput {
  static func provider(data: Data, typeIdentifier: String) -> NSItemProvider {
    let provider = NSItemProvider()
    provider.registerDataRepresentation(forTypeIdentifier: typeIdentifier, visibility: .ownProcess) { finish in
      finish(data, nil)
      return nil
    }
    return provider
  }

  static func canAcceptDrop(_ provider: NSItemProvider) -> Bool {
    imageIdentifier(in: provider) != nil
      || provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
  }

  private static func imageIdentifier(in provider: NSItemProvider) -> String? {
    provider.registeredTypeIdentifiers.first { identifier in
      identifier != UTType.image.identifier && UTType(identifier)?.conforms(to: .image) == true
    } ?? (provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) ? UTType.image.identifier : nil)
  }

  @MainActor
  static func loadImage(from provider: NSItemProvider) async throws -> Data {
    if let identifier = imageIdentifier(in: provider) {
      do {
        return try await loadData(from: provider, identifier: identifier)
      } catch {
        guard provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) else {
          throw error
        }
      }
    }
    if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
      let url = try await loadFileURL(from: provider)
      return try await loadImageData(fromFileURL: url)
    }
    throw CocoaError(.fileReadUnknown)
  }

  @MainActor
  private static func loadData(from provider: NSItemProvider, identifier: String) async throws -> Data {
    try await withCheckedThrowingContinuation { continuation in
      _ = provider.loadDataRepresentation(forTypeIdentifier: identifier) { data, error in
        if let data, !data.isEmpty {
          continuation.resume(returning: data)
        } else {
          continuation.resume(throwing: error ?? CocoaError(.fileReadCorruptFile))
        }
      }
    }
  }

  @MainActor
  private static func loadFileURL(from provider: NSItemProvider) async throws -> URL {
    if provider.canLoadObject(ofClass: NSURL.self) {
      if let url = try? await loadURLObject(from: provider), url.isFileURL {
        return url
      }
    }
    return try await withCheckedThrowingContinuation { continuation in
      _ = provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, error in
        if let url = resolveFileURL(from: item) {
          continuation.resume(returning: url)
        } else {
          continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown))
        }
      }
    }
  }

  @MainActor
  private static func loadURLObject(from provider: NSItemProvider) async throws -> URL {
    try await withCheckedThrowingContinuation { continuation in
      _ = provider.loadObject(ofClass: NSURL.self) { object, error in
        if let url = object as? URL {
          continuation.resume(returning: url)
        } else {
          continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown))
        }
      }
    }
  }

  nonisolated private static func resolveFileURL(from item: NSSecureCoding?) -> URL? {
    if let url = item as? URL {
      return url.isFileURL ? url : nil
    }
    if let data = item as? Data {
      if let nsURL = try? NSURL.object(
        withItemProviderData: data,
        typeIdentifier: UTType.fileURL.identifier
      ) {
        let url = nsURL as URL
        if url.isFileURL { return url }
      }
      if let url = URL(dataRepresentation: data, relativeTo: nil), url.isFileURL {
        return url
      }
      if let string = String(data: data, encoding: .utf8),
        let url = URL(string: string),
        url.isFileURL
      {
        return url
      }
      return nil
    }
    if let string = item as? String, let url = URL(string: string), url.isFileURL {
      return url
    }
    return nil
  }

  nonisolated private static func fileContentType(for url: URL) -> UTType? {
    if let resourceType = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType {
      return resourceType
    }
    if !url.pathExtension.isEmpty {
      return UTType(filenameExtension: url.pathExtension)
    }
    return nil
  }

  private static func loadImageData(fromFileURL url: URL) async throws -> Data {
    try await Task.detached(priority: .userInitiated) {
      let didStartAccessing = url.startAccessingSecurityScopedResource()
      defer {
        if didStartAccessing {
          url.stopAccessingSecurityScopedResource()
        }
      }
      guard let contentType = fileContentType(for: url), contentType.conforms(to: .image) else {
        throw CocoaError(.fileReadUnknown)
      }
      let data = try Data(contentsOf: url)
      guard !data.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
      return data
    }.value
  }

}

#if os(iOS)
import UIKit

@MainActor
extension ComposerImageInput {
  static var adaptiveGlyphIdentifier: String { NSAdaptiveImageGlyph.contentType.identifier }

  // The normal photo pipeline selects the HEIF primary image and uploads a metadata-free JPEG.
  static func provider(for glyph: NSAdaptiveImageGlyph) -> NSItemProvider {
    provider(data: glyph.imageContent, typeIdentifier: adaptiveGlyphIdentifier)
  }

  static func shouldAttachDirectly(_ provider: NSItemProvider) -> Bool {
    // Preserve mixed rich text. The editor extracts its inline images after TextKit inserts it.
    if provider.hasItemConformingToTypeIdentifier(UTType.rtfd.identifier)
      || provider.hasItemConformingToTypeIdentifier(UTType.flatRTFD.identifier) { return false }
    return imageIdentifier(in: provider) != nil
  }

  struct Extraction {
    let text: NSAttributedString
    let selection: NSRange
    let providers: [NSItemProvider]
  }

  static func extractAttachments(from text: NSAttributedString, selection: NSRange) -> Extraction? {
    let marker = "\u{FFFC}"
    let string = text.string as NSString
    let full = NSRange(location: 0, length: text.length)
    guard string.range(of: marker, options: .literal, range: full).location != NSNotFound else { return nil }

    var ranges: [NSRange] = []
    var providers: [NSItemProvider] = []
    var start = 0
    while start < full.length {
      let range = string.range(of: marker, options: .literal, range: NSRange(location: start, length: full.length - start))
      guard range.location != NSNotFound else { break }
      ranges.append(range)
      if let glyph = text.attribute(.adaptiveImageGlyph, at: range.location, effectiveRange: nil) as? NSAdaptiveImageGlyph {
        providers.append(provider(for: glyph))
      } else if let attachment = text.attribute(.attachment, at: range.location, effectiveRange: nil) as? NSTextAttachment,
                let image = attachment.image ?? attachment.contents.flatMap({ UIImage(data: $0) }),
                let png = image.pngData() {
        providers.append(provider(data: png, typeIdentifier: UTType.png.identifier))
      } else {
        // Let the normal media path report that the promised image could not be read.
        providers.append(NSItemProvider())
      }
      start = NSMaxRange(range)
    }

    let stripped = NSMutableAttributedString(attributedString: text)
    for range in ranges.reversed() { stripped.deleteCharacters(in: range) }
    func remap(_ offset: Int) -> Int {
      let offset = min(offset, text.length)
      return offset - ranges.filter { $0.location < offset }.count
    }
    let anchor = remap(selection.location)
    let end = selection.location == NSNotFound ? anchor : remap(NSMaxRange(selection))
    return Extraction(text: stripped, selection: NSRange(location: anchor, length: end - anchor), providers: providers)
  }
}
#endif
