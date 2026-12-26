import Foundation
import simd

/// The encoded bytes of a picture that someone chose. Layers share the same
/// instance, so undo history and copies of a document don't copy the bytes.
public final class StoryPhoto: Sendable {
  public let id: UUID
  public let data: Data
  /// Spoken while editing. This description stays with the in-memory layer.
  public let accessibilityLabel: String?
  /// The size after the camera's orientation is applied.
  public let pixelSize: SIMD2<Double>

  /// Returns nil when the data isn't a picture that ImageIO can read.
  public convenience init?(data: Data, accessibilityLabel: String? = nil) {
    guard let size = ImageDecoder.orientedSize(of: data) else { return nil }
    self.init(data: data, pixelSize: size, accessibilityLabel: accessibilityLabel)
  }

  init(data: Data, pixelSize: SIMD2<Double>, accessibilityLabel: String? = nil) {
    self.accessibilityLabel = accessibilityLabel
    id = UUID()
    self.data = data
    self.pixelSize = pixelSize
  }
}

extension StoryPhoto: Equatable {
  public static func == (lhs: StoryPhoto, rhs: StoryPhoto) -> Bool { lhs.id == rhs.id }
}
