import Foundation

/// Payload encoded by `SharedDraftImporter` and decoded by `IncomingSharedDraftHandler`
/// in the main app via App Group `UserDefaults`.
public struct SharedIncomingPayload: Codable, Equatable, Sendable {
  public let accountDID: String?
  public let text: String?
  public let urls: [String]
  /// File URLs in the App Group container; preferred over inline `images` data.
  public let imageURLs: [String]
  /// Legacy inline image data kept for backward compatibility.
  public let images: [Data]?
  /// Video file URLs in the App Group container.
  public let videoURLs: [String]

  public init(
    accountDID: String? = nil,
    text: String?,
    urls: [String] = [],
    imageURLs: [String] = [],
    images: [Data]? = nil,
    videoURLs: [String] = []
  ) {
    self.accountDID = accountDID
    self.text = text
    self.urls = urls
    self.imageURLs = imageURLs
    self.images = images
    self.videoURLs = videoURLs
  }

  private enum CodingKeys: String, CodingKey {
    case accountDID
    case text
    case urls
    case imageURLs
    case images
    case videoURLs
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.accountDID = try container.decodeIfPresent(String.self, forKey: .accountDID)
    self.text = try container.decodeIfPresent(String.self, forKey: .text)
    self.urls = try container.decodeIfPresent([String].self, forKey: .urls) ?? []
    self.imageURLs = try container.decodeIfPresent([String].self, forKey: .imageURLs) ?? []
    self.images = try container.decodeIfPresent([Data].self, forKey: .images)
    self.videoURLs = try container.decodeIfPresent([String].self, forKey: .videoURLs) ?? []
  }
}
