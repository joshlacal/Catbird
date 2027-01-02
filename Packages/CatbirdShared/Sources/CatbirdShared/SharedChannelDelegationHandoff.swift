import Foundation

/// Reason an iOS Share Extension staged a channel share for main-app handoff instead of
/// refreshing OAuth tokens directly inside the extension process (`OD-1C` §4.3).
public enum SharedChannelHandoffReason: String, Codable, Equatable, Sendable {
  case coldCacheDelegationRefresh = "cold_cache_delegation_refresh"
  case refreshSlotContended = "refresh_slot_contended"
}

/// App Group handoff payload staged by `SharedDraftImporter` when sharing into an OD-1C
/// workspace `#channel` while the local 4.5-minute delegation lease is cold or contended.
///
/// Keeping OAuth refresh inside the main app (coordinated through the shared App Group
/// SQLCipher `channel_delegation_leases` refresh slot) ensures the Share Extension and main
/// app never race DPoP/OAuth refresh token rotation.
public struct SharedChannelSendHandoff: Codable, Equatable, Sendable {
  public static let maxPayloadBytes = 1_024 * 1_024
  public static let defaultMaxAgeMs: Int64 = 15 * 60 * 1_000

  public let id: String
  public let accountDID: String
  public let groupDID: String
  public let channelSpaceUri: String
  public let conversationID: String
  public let text: String?
  public let urls: [String]
  public let imageURLs: [String]
  public let videoURLs: [String]
  public let reason: SharedChannelHandoffReason
  public let holderID: String
  public let stagedAtEpochMs: Int64

  public init(
    id: String = UUID().uuidString.lowercased(),
    accountDID: String,
    groupDID: String,
    channelSpaceUri: String,
    conversationID: String,
    text: String? = nil,
    urls: [String] = [],
    imageURLs: [String] = [],
    videoURLs: [String] = [],
    reason: SharedChannelHandoffReason = .coldCacheDelegationRefresh,
    holderID: String = "ios-share-ext",
    stagedAtEpochMs: Int64 = Int64(Date().timeIntervalSince1970 * 1_000)
  ) {
    self.id = id
    self.accountDID = accountDID
    self.groupDID = groupDID
    self.channelSpaceUri = channelSpaceUri
    self.conversationID = conversationID
    self.text = text
    self.urls = urls
    self.imageURLs = imageURLs
    self.videoURLs = videoURLs
    self.reason = reason
    self.holderID = holderID
    self.stagedAtEpochMs = stagedAtEpochMs
  }

  public func isExpired(
    nowEpochMs: Int64 = Int64(Date().timeIntervalSince1970 * 1_000), maxAgeMs: Int64 = defaultMaxAgeMs
  ) -> Bool {
    guard stagedAtEpochMs > 0 else { return true }
    return nowEpochMs - stagedAtEpochMs > maxAgeMs
  }
}

/// Account-isolated App Group `UserDefaults` storage for `SharedChannelSendHandoff`.
public enum SharedChannelSendHandoffStore {
  public static let key = AppGroupConstants.UserDefaultsKeys.pendingChannelSendHandoff

  @discardableResult
  public static func stage(
    _ handoff: SharedChannelSendHandoff,
    in defaults: UserDefaults? = AppGroupConstants.sharedDefaults
  ) -> Bool {
    guard let defaults,
      !handoff.accountDID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      !handoff.channelSpaceUri.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      !handoff.conversationID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      let data = SharedIPCSerialization.encode(handoff, context: "SharedChannelSendHandoffStore.stage"),
      data.count <= SharedChannelSendHandoff.maxPayloadBytes
    else {
      return false
    }
    defaults.set(data, forKey: key)
    return true
  }

  public static func load(
    forAccountDID accountDID: String,
    in defaults: UserDefaults? = AppGroupConstants.sharedDefaults,
    nowEpochMs: Int64 = Int64(Date().timeIntervalSince1970 * 1_000)
  ) -> SharedChannelSendHandoff? {
    guard let defaults,
      let data = defaults.data(forKey: key),
      let handoff = SharedIPCSerialization.decode(
        SharedChannelSendHandoff.self,
        from: data,
        context: "SharedChannelSendHandoffStore.load"
      )
    else {
      return nil
    }
    if handoff.isExpired(nowEpochMs: nowEpochMs) {
      defaults.removeObject(forKey: key)
      return nil
    }
    guard handoff.accountDID == accountDID else {
      return nil
    }
    return handoff
  }

  public static func clear(
    matchingID id: String? = nil,
    in defaults: UserDefaults? = AppGroupConstants.sharedDefaults
  ) {
    guard let defaults else { return }
    if let id,
      let data = defaults.data(forKey: key),
      let existing = SharedIPCSerialization.decode(
        SharedChannelSendHandoff.self,
        from: data,
        context: "SharedChannelSendHandoffStore.clear"
      ),
      existing.id != id
    {
      return
    }
    defaults.removeObject(forKey: key)
  }
}
