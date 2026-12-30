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

/// Foreground MLS push payload inputs after conversation route resolution.
struct ForegroundMLSPushInput: Sendable, Equatable {
  let ciphertext: String
  let convoId: String
  let messageId: String
  let recipientDid: String
  let epoch: Int?
  let seq: Int?
  let senderHint: String?
}

/// Resolved sender display metadata for foreground MLS notification presentation.
struct ForegroundMLSSenderProfile: Sendable, Equatable {
  let displayName: String?
  let avatarURL: URL?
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
      knownTitle: knownTitle, inMemoryTitle: inMemoryTitle, fetchStoredTitle: fetchStoredTitle
    )
    guard let title = candidate else { return nil }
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
        avatarURL: avatarURL, senderDid: senderDid, recipientDid: recipientDid, environment: env
      )
    else { return }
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
      senderDid: senderDid, recipientDid: recipientDid, containerURL: environment.containerURL
    ) {
      return cached
    }
    guard let avatarURL else { return nil }
    do {
      let (data, response) = try await environment.fetchFallbackData(avatarURL)
      if let httpResponse = response as? HTTPURLResponse, !(200..<300).contains(httpResponse.statusCode) {
        return nil
      }
      guard !data.isEmpty else { return nil }
      return LoadedAvatar(data: data, fileExtension: fileExtension(for: data, mimeType: response?.mimeType))
    } catch {
      return nil
    }
  }

  private static func readCachedAvatar(
    senderDid: String?,
    recipientDid: String,
    containerURL: URL?
  ) -> LoadedAvatar? {
    guard let senderDid, !senderDid.isEmpty, let containerURL,
      let cachedURL = ChatAvatarFiles.fileURL(forDID: senderDid, accountDID: recipientDid, container: containerURL),
      let data = try? Data(contentsOf: cachedURL), !data.isEmpty
    else { return nil }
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

extension ForegroundMLSPushEnrichment {
  /// Strips any device fragment (`#...`) and whitespace from a DID, returning `nil` if empty.
  static func canonicalDID(_ did: String) -> String? {
    let trimmed = did.trimmingCharacters(in: .whitespacesAndNewlines)
    let canonical = trimmed.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: true)
      .first.map(String.init) ?? trimmed
    return canonical.isEmpty ? nil : canonical
  }

  /// Formats the localized notification title for a foreground MLS message.
  static func notificationTitle(senderName: String?, conversationTitle: String?) -> String {
    let nonEmptyTitle = conversationTitle.flatMap { $0.isEmpty ? nil : $0 }
    if let sender = senderName {
      if let convTitle = nonEmptyTitle {
        return String(
          localized: "\(sender) in \(convTitle)",
          comment: "Group chat notification title with sender name and conversation title."
        )
      }
      return sender
    }
    return nonEmptyTitle ?? String(localized: "New Message")
  }

  /// Copies original push metadata and marks it as decrypted to prevent re-processing loops.
  static func decryptedUserInfo(
    base: [AnyHashable: Any],
    message: ForegroundMLSDecryptedMessage,
    canonicalSenderDid: String?
  ) -> [AnyHashable: Any] {
    var modified = base
    modified["_mls_decrypted"] = true
    modified["type"] = "mls_message_decrypted"
    modified["convo_id"] = message.convoId
    modified["recipient_did"] = message.recipientDid
    modified["message_id"] = message.messageId
    if let senderDid = canonicalSenderDid { modified["sender_did"] = senderDid }
    return modified
  }

  /// Constructs the `PushWakePayload` for foreground MLS push decryption.
  static func makeWakePayload(input: ForegroundMLSPushInput, accountDidHash: String) -> PushWakePayload {
    let inlineCiphertext = Data(base64Encoded: input.ciphertext)
    return PushWakePayload(
      kind: "application",
      conversationId: input.convoId,
      generation: Int64(input.epoch ?? 0),
      entrySeq: Int64(input.seq ?? 0),
      messageId: input.messageId,
      recipientAccountHash: accountDidHash,
      fetchRequired: inlineCiphertext == nil,
      senderDid: input.senderHint,
      inlineCiphertext: inlineCiphertext
    )
  }

  /// Resolves sender display metadata across in-memory cache, member DB, and remote profile tiers.
  static func resolveSenderProfile(
    canonicalSenderDid: String?,
    cachedProfile: (String) async -> ForegroundMLSSenderProfile?,
    memberProfile: (String) async -> ForegroundMLSSenderProfile?,
    remoteProfile: (String) async -> ForegroundMLSSenderProfile?
  ) async -> ForegroundMLSSenderProfile {
    guard let senderDid = canonicalSenderDid else {
      return ForegroundMLSSenderProfile(displayName: nil, avatarURL: nil)
    }
    var name: String?
    var avatarURL: URL?
    if let cached = await cachedProfile(senderDid) {
      name = cached.displayName
      avatarURL = cached.avatarURL
    }
    if name == nil, let member = await memberProfile(senderDid) {
      name = member.displayName
      avatarURL = avatarURL ?? member.avatarURL
    }
    if name == nil, let remote = await remoteProfile(senderDid) {
      name = remote.displayName
      avatarURL = avatarURL ?? remote.avatarURL
    }
    return ForegroundMLSSenderProfile(displayName: name, avatarURL: avatarURL)
  }
}

extension NotificationManager {
  /// Decrypts a foreground MLS push wake and falls back to the stored conversation message if needed.
  func processForegroundMLSPush(
    input: ForegroundMLSPushInput,
    resolvedTitle: String?
  ) async throws -> ForegroundMLSDecryptedMessage? {
    let storageRoot = try MLSAppGroupStorage.defaultStorageRoot()
    let accountDidHash = try MLSAppGroupStorage.accountDidHash(for: input.recipientDid)
    let apiClient = await getOrCreateAPIClient(for: input.recipientDid)
    let homeDsEndpoint = apiClient?.environment.endpointURL ?? MLSEnvironment.production.endpointURL
    let wake = ForegroundMLSPushEnrichment.makeWakePayload(input: input, accountDidHash: accountDidHash)

    await getAppStateForUser(input.recipientDid)?.reserveMLSNotificationRead()
    let preview = MLSPushExtensionProcessor.process(
      storageRoot: storageRoot,
      accountDidHash: accountDidHash,
      keystore: MLSPushReadKeyStore(storageRoot: storageRoot),
      transport: PetrelPlatformTransport(atProtoClient: apiClient?.client, homeDsEndpoint: homeDsEndpoint),
      wake: wake,
      postDarwinNotification: false
    )

    if !preview.fallbackGeneric {
      if let recipientState = await getAppStateForUser(input.recipientDid) {
        Task { @MainActor in await recipientState.loadMLSConversations() }
      }
      let knownTitle = ForegroundMLSPushEnrichment.preferredTitle(
        previewTitle: preview.groupTitle, routeTitle: resolvedTitle
      )
      return ForegroundMLSDecryptedMessage(
        plaintext: preview.body, convoId: input.convoId, messageId: preview.messageId,
        recipientDid: input.recipientDid, senderDid: preview.senderDid.isEmpty ? input.senderHint : preview.senderDid,
        conversationTitle: knownTitle, epoch: input.epoch, seq: input.seq
      )
    }

    return await loadCachedForegroundMLSMessage(input: input, resolvedTitle: resolvedTitle)
  }

  private func loadCachedForegroundMLSMessage(
    input: ForegroundMLSPushInput,
    resolvedTitle: String?
  ) async -> ForegroundMLSDecryptedMessage? {
    let entrySeq = Int64(input.seq ?? 0)
    guard let recipientState = await getAppStateForUser(input.recipientDid),
      let coordinator = await recipientState.getOrOpenMLSCoordinator(),
      let messages = try? await coordinator.listMessages(conversationId: input.convoId, limit: 50),
      let cached = messages.first(where: {
        $0.messageId == input.messageId || (input.seq != nil && $0.seq == entrySeq)
      })
    else { return nil }
    return ForegroundMLSDecryptedMessage(
      plaintext: cached.plaintext, convoId: input.convoId, messageId: cached.messageId,
      recipientDid: input.recipientDid, senderDid: cached.senderDid,
      conversationTitle: resolvedTitle, epoch: input.epoch, seq: input.seq
    )
  }
}
