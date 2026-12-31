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

/// An individual staged share entry stored in the App Group pending-share queue.
public struct PendingSharedDraftEntry: Codable, Equatable, Sendable {
  public let id: UUID
  public let payload: SharedIncomingPayload

  public init(id: UUID = UUID(), payload: SharedIncomingPayload) {
    self.id = id
    self.payload = payload
  }
}

/// Helpers for reading, updating, and protecting media referenced by the App Group
/// pending-share queue (`incoming_shared_draft_queue`) and legacy single-slot payload.
public enum PendingSharedDraftQueue: Sendable {
  /// Loads all queued pending share entries in FIFO order.
  public static func loadEntries(from defaults: UserDefaults) -> [PendingSharedDraftEntry] {
    guard let data = defaults.data(forKey: AppGroupConstants.UserDefaultsKeys.incomingSharedDraftQueue) else {
      return []
    }
    return SharedIPCSerialization.decode(
      [PendingSharedDraftEntry].self,
      from: data,
      context: "PendingSharedDraftQueue.loadEntries"
    ) ?? []
  }

  /// Writes `entries` to `incoming_shared_draft_queue`, or removes the key when `entries` is empty.
  @discardableResult
  public static func saveEntries(
    _ entries: [PendingSharedDraftEntry],
    to defaults: UserDefaults
  ) -> Bool {
    let key = AppGroupConstants.UserDefaultsKeys.incomingSharedDraftQueue
    if entries.isEmpty {
      defaults.removeObject(forKey: key)
      defaults.synchronize()
      return true
    }
    guard let data = SharedIPCSerialization.encode(entries, context: "PendingSharedDraftQueue.saveEntries") else {
      return false
    }
    defaults.set(data, forKey: key)
    defaults.synchronize()
    return true
  }

  /// Removes the entry with `id` from `incoming_shared_draft_queue` without touching other entries.
  @discardableResult
  public static func removeEntry(id: UUID, from defaults: UserDefaults) -> Bool {
    var entries = loadEntries(from: defaults)
    let beforeCount = entries.count
    entries.removeAll { $0.id == id }
    guard entries.count != beforeCount else {
      return false
    }
    return saveEntries(entries, to: defaults)
  }

  /// Returns standardized file paths referenced by every queued entry and any legacy single-slot payload.
  public static func allReferencedFilePaths(in defaults: UserDefaults) -> Set<String> {
    var paths = Set<String>()

    for entry in loadEntries(from: defaults) {
      paths.formUnion(filePaths(for: entry.payload))
    }

    if let legacyData = defaults.data(forKey: AppGroupConstants.UserDefaultsKeys.incomingSharedDraft),
      let legacyPayload = SharedIPCSerialization.decode(
        SharedIncomingPayload.self,
        from: legacyData,
        context: "PendingSharedDraftQueue.legacyFilePaths"
      )
    {
      paths.formUnion(filePaths(for: legacyPayload))
    }

    return paths
  }

  private static func filePaths(for payload: SharedIncomingPayload) -> [String] {
    (payload.imageURLs + payload.videoURLs)
      .compactMap(URL.init(string:))
      .filter(\.isFileURL)
      .map { $0.standardizedFileURL.path }
  }
}
