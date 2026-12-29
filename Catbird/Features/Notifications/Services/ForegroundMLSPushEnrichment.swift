import CatbirdMLSCore
import Foundation
import Nuke
import UserNotifications

/// Resolved MLS conversation route including the cached conversation title so
/// foreground push enrichment does not need to re-query `listConversations`.
struct MLSConversationRoute: Sendable, Equatable {
  let conversationID: String
  let groupID: Data
  let title: String?
}

/// Decrypted MLS message context passed into foreground notification presentation.
struct ForegroundMLSDecryptedMessage: Sendable, Equatable {
  let plaintext: String
  let convoId: String
  let messageId: String
  let recipientDid: String
  let senderDid: String?
  let conversationTitle: String?
  let epoch: Int?
  let seq: Int?
}

/// Minimal projection of a stored MLS message used for per-conversation sender attribution.
struct MLSMessageSenderCandidate: Sendable, Equatable {
  let messageId: String
  let epoch: UInt64
  let seq: Int64
  let senderDid: String
}

/// Injectable environment for foreground MLS avatar attachment lookup and fallback fetching.
struct ForegroundMLSAvatarEnvironment: Sendable {
  let containerURL: URL?
  let temporaryDirectory: URL
  let fetchFallbackData: @Sendable (URL) async throws -> (Data, URLResponse?)

  static func live() -> Self {
    Self(
      containerURL: FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: MLSAccountPreferenceKeys.appGroupSuiteName
      ),
      temporaryDirectory: FileManager.default.temporaryDirectory,
      fetchFallbackData: { url in
        let request = Nuke.ImageRequest(url: url)
        return try await Nuke.ImagePipeline.shared.data(for: request)
      }
    )
  }
}

/// Pure and injectable helpers for foreground MLS push enrichment.
enum ForegroundMLSPushEnrichment {
  /// Prefers a non-empty preview group title and falls back to the route's title.
  static func preferredTitle(previewTitle: String?, routeTitle: String?) -> String? {
    normalizedTitle(previewTitle) ?? normalizedTitle(routeTitle)
  }

  /// Resolves a conversation title without redundant SQLite conversation scans,
  /// while still suppressing titles for 1:1 direct messages.
  static func resolveConversationTitle(
    knownTitle: String?,
    recipientDid: String,
    inMemoryTitle: () async -> String?,
    fetchStoredTitle: () async -> String?,
    fetchMembers: () async -> [String]?
  ) async -> String? {
    let candidate = await resolveCandidateTitle(
      knownTitle: knownTitle,
      inMemoryTitle: inMemoryTitle,
      fetchStoredTitle: fetchStoredTitle
    )
    guard let title = candidate else {
      return nil
    }
    // A chat with one other person is named after them, and a title saved when it was
    // made can hold that person's old name, so leave it out and show only the sender.
    if let members = await fetchMembers(), isDirectMessage(members: members, recipientDid: recipientDid) {
      return nil
    }
    return title
  }

  /// Selects the sender DID from messages scoped to a single conversation by `messageId`,
  /// falling back to `(epoch, seq)` when `messageId` is absent or unmatched.
  static func selectSenderDID(
    from messages: [MLSMessageSenderCandidate],
    messageId: String,
    epoch: Int? = nil,
    seq: Int? = nil
  ) -> String? {
    if !messageId.isEmpty,
      let match = messages.first(where: { $0.messageId == messageId && isValidSenderDID($0.senderDid) })
    {
      return match.senderDid
    }
    if let epoch, let seq {
      let targetEpoch = UInt64(max(0, epoch))
      let targetSeq = Int64(seq)
      if let match = messages.first(where: {
        $0.epoch == targetEpoch && $0.seq == targetSeq && isValidSenderDID($0.senderDid)
      }) {
        return match.senderDid
      }
    }
    return nil
  }

  /// Attaches the sender avatar from the local App Group `ChatAvatarFiles` cache when present,
  /// copying into a unique temporary file so `UNNotificationAttachment` never moves or deletes
  /// the shared cache file. Falls back to `Nuke.ImagePipeline.shared` on a local cache miss.
  static func attachProfilePhoto(
    to content: UNMutableNotificationContent,
    avatarURL: URL?,
    senderDid: String?,
    recipientDid: String,
    environment: ForegroundMLSAvatarEnvironment? = nil
  ) async {
    let env = environment ?? .live()
    guard
      let loaded = await loadAvatarData(
        avatarURL: avatarURL,
        senderDid: senderDid,
        recipientDid: recipientDid,
        environment: env
      )
    else {
      return
    }
    let fileURL = env.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).\(loaded.fileExtension)")
    do {
      try loaded.data.write(to: fileURL, options: .atomic)
      let attachment = try UNNotificationAttachment(identifier: "avatar", url: fileURL, options: nil)
      content.attachments = [attachment]
    } catch {
      try? FileManager.default.removeItem(at: fileURL)
    }
  }

  // MARK: - Private helpers

  private struct LoadedAvatar {
    let data: Data
    let fileExtension: String
  }

  private static func resolveCandidateTitle(
    knownTitle: String?,
    inMemoryTitle: () async -> String?,
    fetchStoredTitle: () async -> String?
  ) async -> String? {
    if let title = normalizedTitle(knownTitle) {
      return title
    }
    if let title = normalizedTitle(await inMemoryTitle()) {
      return title
    }
    return normalizedTitle(await fetchStoredTitle())
  }

  private static func normalizedTitle(_ raw: String?) -> String? {
    guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
      return nil
    }
    return trimmed
  }

  private static func isDirectMessage(members: [String], recipientDid: String) -> Bool {
    var others = Set<String>()
    for member in members {
      let root = MLSCredentialBinding.credentialRootDID(member)
      let did = root.isEmpty ? member : root
      guard !did.isEmpty, !MLSCredentialBinding.isSameAccount(did, as: recipientDid) else { continue }
      others.insert(did)
    }
    return others.count == 1
  }

  private static func isValidSenderDID(_ did: String) -> Bool {
    !did.isEmpty && did != "unknown"
  }

  private static func loadAvatarData(
    avatarURL: URL?,
    senderDid: String?,
    recipientDid: String,
    environment: ForegroundMLSAvatarEnvironment
  ) async -> LoadedAvatar? {
    if let cached = readCachedAvatar(
      senderDid: senderDid,
      recipientDid: recipientDid,
      containerURL: environment.containerURL
    ) {
      return cached
    }
    guard let avatarURL else {
      return nil
    }
    do {
      let (data, response) = try await environment.fetchFallbackData(avatarURL)
      if let httpResponse = response as? HTTPURLResponse, !(200..<300).contains(httpResponse.statusCode) {
        return nil
      }
      guard !data.isEmpty else {
        return nil
      }
      let ext = fileExtension(for: data, mimeType: response?.mimeType)
      return LoadedAvatar(data: data, fileExtension: ext)
    } catch {
      return nil
    }
  }

  private static func readCachedAvatar(
    senderDid: String?,
    recipientDid: String,
    containerURL: URL?
  ) -> LoadedAvatar? {
    guard let senderDid, !senderDid.isEmpty,
      let containerURL,
      let cachedURL = ChatAvatarFiles.fileURL(
        forDID: senderDid,
        accountDID: recipientDid,
        container: containerURL
      ),
      let data = try? Data(contentsOf: cachedURL),
      !data.isEmpty
    else {
      return nil
    }
    return LoadedAvatar(data: data, fileExtension: fileExtension(for: data, mimeType: "image/jpeg"))
  }

  private static func fileExtension(for data: Data, mimeType: String?) -> String {
    let head = [UInt8](data.prefix(4))
    if head.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpg" }
    if head.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
    if head.starts(with: [0x47, 0x49, 0x46, 0x38]) { return "gif" }
    switch mimeType {
    case "image/png": return "png"
    case "image/gif": return "gif"
    default: return "jpg"
    }
  }
}
