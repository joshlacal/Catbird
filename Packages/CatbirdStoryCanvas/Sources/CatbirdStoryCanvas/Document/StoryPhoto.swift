import Foundation
import simd

/// The encoded bytes of a picture that someone chose. Layers share the same
/// instance, so undo history and copies of a document don't copy the bytes.
public final class StoryPhoto: Sendable {
  public let id: UUID
  public let data: Data
  /// The size after the camera's orientation is applied.
  public let pixelSize: SIMD2<Double>

  /// Returns nil when the data isn't a picture that ImageIO can read.
  public init?(data: Data) {
    guard let size = ImageDecoder.orientedSize(of: data) else { return nil }
    id = UUID()
    self.data = data
    pixelSize = size
  }
}

extension StoryPhoto: Equatable {
  public static func == (lhs: StoryPhoto, rhs: StoryPhoto) -> Bool { lhs.id == rhs.id }
}
