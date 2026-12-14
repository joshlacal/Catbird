import Foundation
import ImageIO
import UniformTypeIdentifiers

#if canImport(UIKit)
  import UIKit
#endif

/// Validated image bytes extracted from a Share Extension `NSItemProvider`.
public struct ExtractedSharedImage: Sendable, Equatable {
  public let data: Data
  public let fileExtension: String

  public init(data: Data, fileExtension: String) {
    self.data = data
    self.fileExtension = fileExtension
  }
}

/// Extracts and validates real image bytes from Share Extension `NSItemProvider` instances.
///
/// Sharing an in-memory `UIImage` via `UIActivityViewController` registers `"public.image"` with
/// an `NSKeyedArchiver` (`bplist00`) representation when queried via `loadDataRepresentation` or
/// `loadFileRepresentation`. Validating candidates with ImageIO (`CGImageSource`) and falling back
/// to `loadItem` / `UIImage` encoding avoids writing un-decodable plist archives as `.jpg` files.
public enum SharedImageAttachmentExtractor {
  private static let bplistMagic = Data("bplist".utf8)

  private static let preferredImageTypes: [UTType] = [
    .gif, .heic, .heif, .png, .jpeg, .webP, .tiff, .bmp
  ]

  /// Returns `true` when `data` contains at least one image readable by ImageIO.
  public static func isValidImageData(_ data: Data) -> Bool {
    guard !data.isEmpty else { return false }
    let options = [kCGImageSourceShouldCache: false] as CFDictionary
    guard let source = CGImageSourceCreateWithData(data as CFData, options) else { return false }
    return CGImageSourceGetCount(source) > 0
  }

  /// Returns `true` when the file at `url` contains at least one image readable by ImageIO.
  public static func isValidImageFile(at url: URL) -> Bool {
    guard url.isFileURL else { return false }
    let options = [kCGImageSourceShouldCache: false] as CFDictionary
    guard let source = CGImageSourceCreateWithURL(url as CFURL, options) else { return false }
    return CGImageSourceGetCount(source) > 0
  }

  /// Resolves a normalized file extension from ImageIO headers (e.g. `"jpg"`, `"png"`, `"gif"`, `"heic"`).
  public static func preferredFileExtension(for data: Data, fallback: String = "jpg") -> String {
    let options = [kCGImageSourceShouldCache: false] as CFDictionary
    guard let source = CGImageSourceCreateWithData(data as CFData, options),
      let typeID = CGImageSourceGetType(source) as String?,
      let ext = UTType(typeID)?.preferredFilenameExtension
    else {
      return normalizedExtension(fallback)
    }
    return normalizedExtension(ext)
  }

  /// Resolves a normalized file extension from ImageIO headers on disk.
  public static func preferredFileExtension(forFileAt url: URL, fallback: String = "jpg") -> String {
    let options = [kCGImageSourceShouldCache: false] as CFDictionary
    if let source = CGImageSourceCreateWithURL(url as CFURL, options),
      let typeID = CGImageSourceGetType(source) as String?,
      let ext = UTType(typeID)?.preferredFilenameExtension
    {
      return normalizedExtension(ext)
    }
    return normalizedExtension(url.pathExtension.isEmpty ? fallback : url.pathExtension)
  }

  /// Concrete image type identifiers registered on `provider`, ordered so animated GIF and
  /// lossless/native image representations are tried before abstract or UIKit-internal types.
  public static func preferredConcreteImageTypeIdentifiers(in provider: NSItemProvider) -> [String] {
    let registered = provider.registeredTypeIdentifiers
    var ordered: [String] = []
    var seen = Set<String>()

    for preferred in preferredImageTypes {
      for identifier in registered where !seen.contains(identifier) {
        guard isConcreteImageIdentifier(identifier),
          let type = UTType(identifier),
          type.conforms(to: preferred)
        else { continue }
        seen.insert(identifier)
        ordered.append(identifier)
      }
    }

    for identifier in registered where !seen.contains(identifier) {
      guard isConcreteImageIdentifier(identifier),
        let type = UTType(identifier),
        type.conforms(to: .image)
      else { continue }
      seen.insert(identifier)
      ordered.append(identifier)
    }

    return ordered
  }

  #if canImport(UIKit)
    /// Encodes a `UIImage` into valid JPEG or PNG bytes (preserving alpha when present).
    public static func encodeUIImage(_ image: UIImage) -> ExtractedSharedImage? {
      let hasAlpha: Bool
      switch image.cgImage?.alphaInfo {
      case nil, .none, .noneSkipFirst, .noneSkipLast:
        hasAlpha = false
      default:
        hasAlpha = true
      }

      let encoded =
        hasAlpha
        ? (image.pngData() ?? image.jpegData(compressionQuality: 0.92))
        : (image.jpegData(compressionQuality: 0.92) ?? image.pngData())
      guard let data = encoded, isValidImageData(data) else { return nil }
      return ExtractedSharedImage(data: data, fileExtension: preferredFileExtension(for: data))
    }

    /// Decodes an `NSKeyedArchiver` (`bplist00`) archived `UIImage` back into real image bytes.
    public static func decodeArchivedUIImageData(_ data: Data) -> ExtractedSharedImage? {
      guard data.starts(with: bplistMagic),
        let image = try? NSKeyedUnarchiver.unarchivedObject(ofClass: UIImage.self, from: data)
      else { return nil }
      return encodeUIImage(image)
    }
  #endif

  /// Returns validated image bytes from `data`, rescuing archived `UIImage` plists on iOS.
  public static func normalizedImageData(from data: Data) -> ExtractedSharedImage? {
    if isValidImageData(data) {
      return ExtractedSharedImage(data: data, fileExtension: preferredFileExtension(for: data))
    }
    #if canImport(UIKit)
      return decodeArchivedUIImageData(data)
    #else
      return nil
    #endif
  }

  /// Rescues archived `UIImage` plist bytes into real image bytes, leaving all other inputs
  /// untouched so callers with non-archived data preserve their existing behavior.
  public static func rescuedImageData(from data: Data) -> Data {
    if isValidImageData(data) {
      return data
    }
    #if canImport(UIKit)
      if let decoded = decodeArchivedUIImageData(data) {
        return decoded.data
      }
    #endif
    return data
  }

  /// Extracts a validated image from `provider` and saves it directly into `directory`.
  ///
  /// Uses file-representation copying for concrete image files (keeping memory usage low inside
  /// Share Extensions) and falls back to `loadItem` / `UIImage` encoding when the provider yields
  /// an in-memory `UIImage` or archived `bplist00` representation.
  public static func saveImage(
    from provider: NSItemProvider,
    toDirectory directory: URL,
    fileManager: FileManager = .default
  ) async -> URL? {
    if let saved = await saveConcreteImage(from: provider, toDirectory: directory, fileManager: fileManager) {
      return saved
    }
    if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier),
      let saved = await saveAbstractImage(from: provider, toDirectory: directory, fileManager: fileManager)
    {
      return saved
    }
    if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
      return await loadImageFromFileURLItem(from: provider, toDirectory: directory, fileManager: fileManager)
    }
    return nil
  }
}

// MARK: - Provider Extraction Helpers

extension SharedImageAttachmentExtractor {
  private static func isConcreteImageIdentifier(_ identifier: String) -> Bool {
    identifier != UTType.image.identifier && identifier != "com.apple.uikit.image"
  }

  private static func normalizedExtension(_ raw: String) -> String {
    let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    return (lower == "jpeg" || lower.isEmpty) ? "jpg" : lower
  }

  private static func saveConcreteImage(
    from provider: NSItemProvider,
    toDirectory directory: URL,
    fileManager: FileManager
  ) async -> URL? {
    for identifier in preferredConcreteImageTypeIdentifiers(in: provider) {
      if let copied = await copyValidatedImageFile(
        from: provider, typeIdentifier: identifier, toDirectory: directory, fileManager: fileManager
      ) {
        return copied
      }
      if let data = await loadDataRepresentation(from: provider, typeIdentifier: identifier),
        let normalized = normalizedImageData(from: data),
        let saved = writeExtractedImage(normalized, toDirectory: directory)
      {
        return saved
      }
    }
    return nil
  }

  private static func saveAbstractImage(
    from provider: NSItemProvider,
    toDirectory directory: URL,
    fileManager: FileManager
  ) async -> URL? {
    let imageType = UTType.image.identifier
    // Try loadItem first so UIActivityViewController's UIImage providers yield UIImage directly
    // instead of an NSKeyedArchiver bplist00 payload.
    if let saved = await loadImageViaItem(
      from: provider, typeIdentifier: imageType, toDirectory: directory, fileManager: fileManager
    ) {
      return saved
    }
    if let copied = await copyValidatedImageFile(
      from: provider, typeIdentifier: imageType, toDirectory: directory, fileManager: fileManager
    ) {
      return copied
    }
    if let data = await loadDataRepresentation(from: provider, typeIdentifier: imageType),
      let normalized = normalizedImageData(from: data),
      let saved = writeExtractedImage(normalized, toDirectory: directory)
    {
      return saved
    }
    #if canImport(UIKit)
      if provider.canLoadObject(ofClass: UIImage.self),
        let image = await loadUIImageObject(from: provider),
        let encoded = encodeUIImage(image),
        let saved = writeExtractedImage(encoded, toDirectory: directory)
      {
        return saved
      }
    #endif
    return nil
  }

  private static func writeExtractedImage(_ extracted: ExtractedSharedImage, toDirectory directory: URL) -> URL? {
    let destURL = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension(extracted.fileExtension)
    return (try? extracted.data.write(to: destURL, options: .atomic)) != nil ? destURL : nil
  }

  private static func copyValidatedImageFile(
    from provider: NSItemProvider,
    typeIdentifier: String,
    toDirectory directory: URL,
    fileManager: FileManager
  ) async -> URL? {
    nonisolated(unsafe) let unsafeProvider = provider
    nonisolated(unsafe) let unsafeFileManager = fileManager
    return await withCheckedContinuation { continuation in
      _ = unsafeProvider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { tempURL, _ in
        guard let tempURL, isValidImageFile(at: tempURL) else {
          continuation.resume(returning: nil)
          return
        }
        let ext = preferredFileExtension(forFileAt: tempURL)
        let destURL = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
        do {
          try unsafeFileManager.copyItem(at: tempURL, to: destURL)
          continuation.resume(returning: destURL)
        } catch {
          continuation.resume(returning: nil)
        }
      }
    }
  }

  private static func loadDataRepresentation(from provider: NSItemProvider, typeIdentifier: String) async -> Data? {
    nonisolated(unsafe) let unsafeProvider = provider
    return await withCheckedContinuation { continuation in
      _ = unsafeProvider.loadDataRepresentation(forTypeIdentifier: typeIdentifier) { data, _ in
        continuation.resume(returning: data)
      }
    }
  }

  private static func loadImageViaItem(
    from provider: NSItemProvider,
    typeIdentifier: String,
    toDirectory directory: URL,
    fileManager: FileManager
  ) async -> URL? {
    nonisolated(unsafe) let unsafeProvider = provider
    nonisolated(unsafe) let unsafeFileManager = fileManager
    return await withCheckedContinuation { continuation in
      unsafeProvider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, _ in
        #if canImport(UIKit)
          if let image = item as? UIImage {
            let saved = encodeUIImage(image).flatMap { writeExtractedImage($0, toDirectory: directory) }
            continuation.resume(returning: saved)
            return
          }
        #endif
        if let url = item as? URL, url.isFileURL {
          continuation.resume(
            returning: copySecurityScopedImageURL(url, toDirectory: directory, fileManager: unsafeFileManager)
          )
          return
        }
        if let data = item as? Data, let normalized = normalizedImageData(from: data) {
          continuation.resume(returning: writeExtractedImage(normalized, toDirectory: directory))
          return
        }
        continuation.resume(returning: nil)
      }
    }
  }

  private static func loadImageFromFileURLItem(
    from provider: NSItemProvider,
    toDirectory directory: URL,
    fileManager: FileManager
  ) async -> URL? {
    nonisolated(unsafe) let unsafeProvider = provider
    nonisolated(unsafe) let unsafeFileManager = fileManager
    return await withCheckedContinuation { continuation in
      let fileURLType = UTType.fileURL.identifier
      unsafeProvider.loadItem(forTypeIdentifier: fileURLType, options: nil) { item, _ in
        guard let url = resolveFileURL(from: item) else {
          continuation.resume(returning: nil)
          return
        }
        continuation.resume(
          returning: copySecurityScopedImageURL(url, toDirectory: directory, fileManager: unsafeFileManager)
        )
      }
    }
  }

  private static func resolveFileURL(from item: NSSecureCoding?) -> URL? {
    if let url = item as? URL { return url.isFileURL ? url : nil }
    if let data = item as? Data {
      if let url = URL(dataRepresentation: data, relativeTo: nil), url.isFileURL { return url }
      if let str = String(data: data, encoding: .utf8), let url = URL(string: str), url.isFileURL {
        return url
      }
    }
    if let str = item as? String, let url = URL(string: str), url.isFileURL { return url }
    return nil
  }

  private static func copySecurityScopedImageURL(
    _ url: URL,
    toDirectory directory: URL,
    fileManager: FileManager
  ) -> URL? {
    let accessed = url.startAccessingSecurityScopedResource()
    defer { if accessed { url.stopAccessingSecurityScopedResource() } }
    if isValidImageFile(at: url) {
      let ext = preferredFileExtension(forFileAt: url)
      let destURL = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
      if (try? fileManager.copyItem(at: url, to: destURL)) != nil {
        return destURL
      }
    }
    if let data = try? Data(contentsOf: url), let normalized = normalizedImageData(from: data) {
      return writeExtractedImage(normalized, toDirectory: directory)
    }
    return nil
  }

  #if canImport(UIKit)
    private static func loadUIImageObject(from provider: NSItemProvider) async -> UIImage? {
      nonisolated(unsafe) let unsafeProvider = provider
      return await withCheckedContinuation { continuation in
        _ = unsafeProvider.loadObject(ofClass: UIImage.self) { object, _ in
          continuation.resume(returning: object as? UIImage)
        }
      }
    }
  #endif
}
