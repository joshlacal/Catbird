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

  private static func imageIdentifier(in provider: NSItemProvider) -> String? {
    provider.registeredTypeIdentifiers.first { identifier in
      identifier != UTType.image.identifier && UTType(identifier)?.conforms(to: .image) == true
    } ?? (provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) ? UTType.image.identifier : nil)
  }

  @MainActor
  static func loadImage(from provider: NSItemProvider) async throws -> Data {
    guard let identifier = imageIdentifier(in: provider) else { throw CocoaError(.fileReadUnknown) }
    return try await loadData(from: provider, identifier: identifier)
  }

  @MainActor
  private static func loadData(from provider: NSItemProvider, identifier: String) async throws -> Data {
    try await withCheckedThrowingContinuation { continuation in
      _ = provider.loadDataRepresentation(forTypeIdentifier: identifier) { data, error in
        if let data, !data.isEmpty { continuation.resume(returning: data) }
        else { continuation.resume(throwing: error ?? CocoaError(.fileReadCorruptFile)) }
      }
    }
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
