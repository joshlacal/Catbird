import Foundation

// MARK: - TileRecord

/// An AT Protocol record containing a tile
/// Corresponds to ing.dasl.masl#main
struct TileRecord: Codable, Hashable, Sendable {
  /// The DRISL CID of the MASL for the tile
  let cid: String
  /// The MASL manifest content
  let tile: TileManifest
  /// Creation timestamp
  let createdAt: Date

  enum CodingKeys: String, CodingKey {
    case cid, tile, createdAt
  }

  init(cid: String, tile: TileManifest, createdAt: Date) {
    self.cid = cid
    self.tile = tile
    self.createdAt = createdAt
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    cid = try container.decode(String.self, forKey: .cid)
    tile = try container.decode(TileManifest.self, forKey: .tile)

    if let dateString = try? container.decode(String.self, forKey: .createdAt) {
      guard let parsed = Self.parseISO8601Date(dateString) else {
        throw DecodingError.dataCorruptedError(
          forKey: .createdAt,
          in: container,
          debugDescription: "Invalid RFC 3339 / ISO-8601 timestamp: \(dateString)"
        )
      }
      createdAt = parsed
    } else {
      createdAt = try container.decode(Date.self, forKey: .createdAt)
    }
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(cid, forKey: .cid)
    try container.encode(tile, forKey: .tile)
    try container.encode(Self.formatISO8601Date(createdAt), forKey: .createdAt)
  }

  // MARK: - ISO-8601 Helpers

  private static func parseISO8601Date(_ string: String) -> Date? {
    let fractional = ISO8601DateFormatter()
    fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = fractional.date(from: string) {
      return date
    }

    let plain = ISO8601DateFormatter()
    plain.formatOptions = [.withInternetDateTime]
    return plain.date(from: string)
  }

  private static func formatISO8601Date(_ date: Date) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: date)
  }
}
