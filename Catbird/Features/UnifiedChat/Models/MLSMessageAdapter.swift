import CatbirdMLSCore
import Foundation
import os
import Petrel
import PetrelCatbird

struct MLSMessageDisplayOrderKey: Comparable, Sendable {
  let epoch: Int
  let sequence: Int
  let sentAt: Date
  let messageID: String

  static func < (lhs: MLSMessageDisplayOrderKey, rhs: MLSMessageDisplayOrderKey) -> Bool {
    // The server `sequence` is the canonical, conversation-global delivery
    // order for MLS messages and is the SOLE ordering authority. epoch is not
    // used: sequence is already globally monotonic across epochs.
    //
    // This comparator must be a strict weak ordering — Array.sort produces
    // undefined, visibly out-of-order results otherwise. The previous version
    // compared some pairs by `sequence` and others by `sentAt`; because server-
    // sequence order and wall-clock order can disagree (optimistic local sends
    // with seq=0, redelivered past-epoch messages, sender clock skew), that mix
    // was INTRANSITIVE (A<B by seq, B<C by time, C<A by time) and corrupted the
    // whole sort.
    let lhsHasSeq = lhs.sequence > 0
    let rhsHasSeq = rhs.sequence > 0

    // Both confirmed: server sequence wins, full stop.
    if lhsHasSeq && rhsHasSeq {
      if lhs.sequence != rhs.sequence { return lhs.sequence < rhs.sequence }
      return lhs.messageID < rhs.messageID
    }
    // Exactly one confirmed: the sequenced (delivered) message always precedes a
    // not-yet-sequenced one (an optimistic local send, or a row whose seq has
    // not loaded yet — both are the newest content and belong at the bottom).
    if lhsHasSeq != rhsHasSeq {
      return lhsHasSeq
    }
    // Neither sequenced yet: fall back to send time, then id for stability.
    if lhs.sentAt != rhs.sentAt { return lhs.sentAt < rhs.sentAt }
    return lhs.messageID < rhs.messageID
  }
}

/// Adapter that conforms MLS messages to UnifiedChatMessage
struct MLSMessageAdapter: UnifiedChatMessage {
  struct MLSProfileData: Sendable, Equatable {
    let displayName: String?
    let avatarURL: URL?
    let handle: String?
  }

  struct MLSMessageDebugInfo: Sendable {
    let messageID: String
    let conversationID: String
    let senderDID: String
    let sentAt: Date
    let epoch: Int?
    let sequence: Int?
    let processingError: String?
    let processingAttempts: Int?
    let validationFailureReason: String?
  }

  private struct MessageMetadata: Sendable, Equatable {
    let id: String
    let convoID: String
    let text: String
    let isSystemMessage: Bool
    /// The text is a status line that is shown after the sender's name.
    let namesSender: Bool
    let senderDID: String
    let sentAt: Date
    let embed: MLSEmbedData?
    let epoch: Int?
    let sequence: Int?
    let processingError: String?
    let processingAttempts: Int?
    let validationFailureReason: String?
    let isEdited: Bool
    let editedAt: Date?
    let isTombstone: Bool
    let deletedAt: Date?
    let replyToMessageID: String?
    let isCollapsedByLocalBlock: Bool
  }

  private final class Backing: Sendable {
    // Every change to row content creates a new backing. Position within a group
    // is computed separately because it also depends on neighboring messages.
    let renderSignature = OSAllocatedUnfairLock<String?>(initialState: nil)
    let metadata: MessageMetadata
    let diffableID: String
    let currentUserDID: String
    let isFromCurrentUser: Bool
    let senderProfile: MLSProfileData?
    let reactionsList: [MLSMessageReaction]
    let cachedUnifiedReactions: [UnifiedReaction]
    let cachedUnifiedEmbed: UnifiedEmbed?
    let replyContext: UnifiedMessageReplyContext?
    let currentSendState: MessageSendState
    let storedOriginalMessage: DecryptedMLSMessage?

    init(
      metadata: MessageMetadata,
      diffableID: String,
      currentUserDID: String,
      isFromCurrentUser: Bool,
      senderProfile: MLSProfileData?,
      reactionsList: [MLSMessageReaction],
      cachedUnifiedReactions: [UnifiedReaction],
      cachedUnifiedEmbed: UnifiedEmbed?,
      replyContext: UnifiedMessageReplyContext?,
      currentSendState: MessageSendState,
      storedOriginalMessage: DecryptedMLSMessage?
    ) {
      self.metadata = metadata
      self.diffableID = diffableID
      self.currentUserDID = currentUserDID
      self.isFromCurrentUser = isFromCurrentUser
      self.senderProfile = senderProfile
      self.reactionsList = reactionsList
      self.cachedUnifiedReactions = cachedUnifiedReactions
      self.cachedUnifiedEmbed = cachedUnifiedEmbed
      self.replyContext = replyContext
      self.currentSendState = currentSendState
      self.storedOriginalMessage = storedOriginalMessage
    }
  }

  private let backing: Backing
  var mentionRoster: ChatMentionLinking.Roster = [:]

  private var metadata: MessageMetadata { backing.metadata }
  /// Stable collection-view identity. Equals `id` except for messages that
  /// confirmed an optimistic pending send, which keep the pending entry's
  /// identity so the bubble reconfigures in place (no delete+insert flicker).
  var diffableID: String { backing.diffableID }
  var currentUserDID: String { backing.currentUserDID }
  var isFromCurrentUser: Bool { backing.isFromCurrentUser }
  var senderProfile: MLSProfileData? { backing.senderProfile }
  private var reactionsList: [MLSMessageReaction] { backing.reactionsList }
  private var cachedUnifiedReactions: [UnifiedReaction] { backing.cachedUnifiedReactions }
  private var cachedUnifiedEmbed: UnifiedEmbed? { backing.cachedUnifiedEmbed }
  private var currentSendState: MessageSendState { backing.currentSendState }
  var originalMessage: DecryptedMLSMessage {
    backing.storedOriginalMessage ?? DecryptedMLSMessage(
      id: backing.metadata.id,
      convoId: backing.metadata.convoID,
      text: backing.metadata.text,
      senderDID: backing.metadata.senderDID,
      createdAt: backing.metadata.sentAt,
      embed: backing.metadata.embed
    )
  }

  private init(backing: Backing) {
    self.backing = backing
  }

  init?(
    messageView: BlueCatbirdChatDefs.ApplicationEntry,
    payload: MLSMessagePayload,
    senderDID: String,
    currentUserDID: String,
    senderProfile: MLSProfileData? = nil,
    reactions: [MLSMessageReaction] = [],
    replyContext: UnifiedMessageReplyContext? = nil,
    sendState: MessageSendState = .sent
  ) {
    guard let epoch = messageView.epoch,
          let decryptedMessage = DecryptedMLSMessage(
            messageView: messageView,
            payload: payload,
            senderDID: senderDID
          ) else {
      return nil
    }
    let status = (try? payload.encodeToJSON()).flatMap(MLSStoredStatusLine.init(payloadJSON:))
    let text = status?.text ?? payload.text ?? ""
    let metadata = MessageMetadata(
      id: messageView.id,
      convoID: messageView.convoId,
      text: text,
      isSystemMessage: status != nil,
      namesSender: status != nil,
      senderDID: senderDID,
      sentAt: messageView.createdAt.date,
      embed: payload.embed,
      epoch: epoch,
      sequence: messageView.seq,
      processingError: nil,
      processingAttempts: nil,
      validationFailureReason: nil,
      isEdited: false,
      editedAt: nil,
      isTombstone: false,
      deletedAt: nil,
      replyToMessageID: payload.replyTo?.messageId,
      isCollapsedByLocalBlock: false
    )
    self.backing = Backing(
      metadata: metadata,
      diffableID: metadata.id,
      currentUserDID: currentUserDID,
      isFromCurrentUser: MLSCredentialBinding.isSameAccount(senderDID, as: currentUserDID),
      senderProfile: senderProfile,
      reactionsList: reactions,
      cachedUnifiedReactions: Self.makeUnifiedReactions(
        reactions,
        messageID: metadata.id,
        currentUserDID: currentUserDID
      ),
      cachedUnifiedEmbed: Self.convertEmbedStatic(payload.embed),
      replyContext: replyContext,
      currentSendState: sendState,
      storedOriginalMessage: decryptedMessage
    )
  }

  init(
    message: DecryptedMLSMessage,
    currentUserDID: String,
    senderProfile: MLSProfileData? = nil,
    reactions: [MLSMessageReaction] = [],
    replyContext: UnifiedMessageReplyContext? = nil,
    sendState: MessageSendState = .sent
  ) {
    let status = (try? message.payload.encodeToJSON()).flatMap(MLSStoredStatusLine.init(payloadJSON:))
    let text = status?.text ?? message.payload.text ?? ""
    let metadata = MessageMetadata(
      id: message.id,
      convoID: message.convoId,
      text: text,
      isSystemMessage: status != nil,
      namesSender: status != nil,
      senderDID: message.senderDID,
      sentAt: message.createdAt,
      embed: message.embed,
      epoch: nil,
      sequence: nil,
      processingError: nil,
      processingAttempts: nil,
      validationFailureReason: nil,
      isEdited: false,
      editedAt: nil,
      isTombstone: false,
      deletedAt: nil,
      replyToMessageID: message.payload.replyTo?.messageId,
      isCollapsedByLocalBlock: false
    )
    self.backing = Backing(
      metadata: metadata,
      diffableID: message.id,
      currentUserDID: currentUserDID,
      isFromCurrentUser: MLSCredentialBinding.isSameAccount(message.senderDID, as: currentUserDID),
      senderProfile: senderProfile,
      reactionsList: reactions,
      cachedUnifiedReactions: Self.makeUnifiedReactions(
        reactions,
        messageID: message.id,
        currentUserDID: currentUserDID
      ),
      cachedUnifiedEmbed: Self.convertEmbedStatic(message.embed),
      replyContext: replyContext,
      currentSendState: sendState,
      storedOriginalMessage: message
    )
  }

  /// Simplified initializer for creating adapters from storage data
  /// Used when we don't have a full DecryptedMLSMessage or MessageView
  init(
    id: String,
    convoID: String = "",
    text: String,
    senderDID: String,
    currentUserDID: String,
    sentAt: Date,
    isSystemMessage: Bool = false,
    namesSender: Bool = false,
    isEdited: Bool = false,
    editedAt: Date? = nil,
    isTombstone: Bool = false,
    deletedAt: Date? = nil,
    senderProfile: MLSProfileData? = nil,
    reactions: [MLSMessageReaction] = [],
    embed: MLSEmbedData? = nil,
    replyToMessageID: String? = nil,
    replyContext: UnifiedMessageReplyContext? = nil,
    sendState: MessageSendState = .sent,
    epoch: Int? = nil,
    sequence: Int? = nil,
    processingError: String? = nil,
    processingAttempts: Int? = nil,
    validationFailureReason: String? = nil,
    diffableID: String? = nil,
    precomputedIsFromCurrentUser: Bool? = nil,
    isCollapsedByLocalBlock: Bool = false
  ) {
    let metadata = MessageMetadata(
      id: id,
      convoID: convoID,
      text: text,
      isSystemMessage: isSystemMessage,
      namesSender: namesSender,
      senderDID: senderDID,
      sentAt: sentAt,
      embed: embed,
      epoch: epoch,
      sequence: sequence,
      processingError: processingError,
      processingAttempts: processingAttempts,
      validationFailureReason: validationFailureReason,
      isEdited: isEdited,
      editedAt: editedAt,
      isTombstone: isTombstone,
      deletedAt: deletedAt,
      replyToMessageID: replyToMessageID,
      isCollapsedByLocalBlock: isCollapsedByLocalBlock
    )
    self.backing = Backing(
      metadata: metadata,
      diffableID: diffableID ?? id,
      currentUserDID: currentUserDID,
      isFromCurrentUser: precomputedIsFromCurrentUser
        ?? MLSCredentialBinding.isSameAccount(senderDID, as: currentUserDID),
      senderProfile: senderProfile,
      reactionsList: reactions,
      cachedUnifiedReactions: Self.makeUnifiedReactions(
        reactions,
        messageID: id,
        currentUserDID: currentUserDID
      ),
      cachedUnifiedEmbed: Self.convertEmbedStatic(embed),
      replyContext: replyContext,
      currentSendState: sendState,
      storedOriginalMessage: nil
    )
  }

  /// Fast zero-reparse copy when only sender profile, reaction gating, and/or reply context updates.
  func withUpdatedProfile(
    _ updatedProfile: MLSProfileData?,
    reactions overrideReactions: [MLSMessageReaction]? = nil,
    replyContext overrideReplyContext: UnifiedMessageReplyContext?? = nil
  ) -> MLSMessageAdapter {
    let nextReactions = overrideReactions ?? reactionsList
    let nextUnifiedReactions = overrideReactions != nil
      ? Self.makeUnifiedReactions(nextReactions, messageID: metadata.id, currentUserDID: currentUserDID)
      : cachedUnifiedReactions
    let nextReplyContext = overrideReplyContext ?? backing.replyContext
    return MLSMessageAdapter(
      backing: Backing(
        metadata: metadata,
        diffableID: diffableID,
        currentUserDID: currentUserDID,
        isFromCurrentUser: isFromCurrentUser,
        senderProfile: updatedProfile,
        reactionsList: nextReactions,
        cachedUnifiedReactions: nextUnifiedReactions,
        cachedUnifiedEmbed: cachedUnifiedEmbed,
        replyContext: nextReplyContext,
        currentSendState: currentSendState,
        storedOriginalMessage: backing.storedOriginalMessage
      )
    )
  }

  /// Fast zero-reparse copy when only hydrated reply context updates (e.g. referenced message edited/deleted).
  func withUpdatedReplyContext(_ updatedReplyContext: UnifiedMessageReplyContext?) -> MLSMessageAdapter {
    MLSMessageAdapter(
      backing: Backing(
        metadata: metadata,
        diffableID: diffableID,
        currentUserDID: currentUserDID,
        isFromCurrentUser: isFromCurrentUser,
        senderProfile: senderProfile,
        reactionsList: reactionsList,
        cachedUnifiedReactions: cachedUnifiedReactions,
        cachedUnifiedEmbed: cachedUnifiedEmbed,
        replyContext: updatedReplyContext,
        currentSendState: currentSendState,
        storedOriginalMessage: backing.storedOriginalMessage
      )
    )
  }

  /// Fast zero-reparse copy when reactions change on an existing confirmed message.
  func withUpdatedReactions(_ updatedReactions: [MLSMessageReaction]) -> MLSMessageAdapter {
    MLSMessageAdapter(
      backing: Backing(
        metadata: metadata,
        diffableID: diffableID,
        currentUserDID: currentUserDID,
        isFromCurrentUser: isFromCurrentUser,
        senderProfile: senderProfile,
        reactionsList: updatedReactions,
        cachedUnifiedReactions: Self.makeUnifiedReactions(
          updatedReactions,
          messageID: metadata.id,
          currentUserDID: currentUserDID
        ),
        cachedUnifiedEmbed: cachedUnifiedEmbed,
        replyContext: backing.replyContext,
        currentSendState: currentSendState,
        storedOriginalMessage: backing.storedOriginalMessage
      )
    )
  }

  /// Fast copy when a confirmed message's text is edited in place.
  func withEditedText(_ newText: String, editedAt: Date) -> MLSMessageAdapter {
    let updatedMeta = MessageMetadata(
      id: metadata.id,
      convoID: metadata.convoID,
      text: newText,
      isSystemMessage: metadata.isSystemMessage,
      namesSender: metadata.namesSender,
      senderDID: metadata.senderDID,
      sentAt: metadata.sentAt,
      embed: metadata.embed,
      epoch: metadata.epoch,
      sequence: metadata.sequence,
      processingError: metadata.processingError,
      processingAttempts: metadata.processingAttempts,
      validationFailureReason: metadata.validationFailureReason,
      isEdited: true,
      editedAt: editedAt,
      isTombstone: metadata.isTombstone,
      deletedAt: metadata.deletedAt,
      replyToMessageID: metadata.replyToMessageID,
      isCollapsedByLocalBlock: metadata.isCollapsedByLocalBlock
    )
    return MLSMessageAdapter(
      backing: Backing(
        metadata: updatedMeta,
        diffableID: diffableID,
        currentUserDID: currentUserDID,
        isFromCurrentUser: isFromCurrentUser,
        senderProfile: senderProfile,
        reactionsList: reactionsList,
        cachedUnifiedReactions: cachedUnifiedReactions,
        cachedUnifiedEmbed: cachedUnifiedEmbed,
        replyContext: backing.replyContext,
        currentSendState: currentSendState,
        storedOriginalMessage: nil
      )
    )
  }

  /// Accessor for the MLS profile data
  var mlsProfile: MLSProfileData? {
    senderProfile
  }

  /// Accessor for the raw MLS embed data (used when rebuilding adapters)
  var mlsEmbed: MLSEmbedData? {
    metadata.embed
  }

  var mlsConversationID: String {
    metadata.convoID
  }

  var mlsEpoch: Int? {
    metadata.epoch
  }

  var mlsSequence: Int? {
    metadata.sequence
  }

  var replyToMessageID: String? {
    metadata.replyToMessageID
  }

  /// The server sequence is scoped to the stable conversation, while MLS epoch is
  /// scoped to the current group and may reset when recovery rotates the group.
  var displayOrderKey: MLSMessageDisplayOrderKey {
    MLSMessageDisplayOrderKey(
      epoch: metadata.epoch ?? 0,
      sequence: metadata.sequence ?? 0,
      sentAt: metadata.sentAt,
      messageID: metadata.id
    )
  }

  static func sortsInDisplayOrder(_ lhs: MLSMessageAdapter, _ rhs: MLSMessageAdapter) -> Bool {
    lhs.displayOrderKey < rhs.displayOrderKey
  }

  static func sortedForDisplay(_ messages: [MLSMessageAdapter]) -> [MLSMessageAdapter] {
    if messages.count <= 1 {
      return messages
    }

    var isAlreadySequencedAndSorted = true
    var prevSeq = 0
    var prevID = ""
    for message in messages {
      let seq = message.mlsSequence ?? 0
      guard seq > 0 else {
        isAlreadySequencedAndSorted = false
        break
      }
      if seq < prevSeq || (seq == prevSeq && !(prevID < message.id)) {
        isAlreadySequencedAndSorted = false
        break
      }
      prevSeq = seq
      prevID = message.id
    }
    if isAlreadySequencedAndSorted {
      return messages
    }

    var sequenced: [MLSMessageAdapter] = []
    var unsequenced: [MLSMessageAdapter] = []
    sequenced.reserveCapacity(messages.count)
    unsequenced.reserveCapacity(messages.count)

    for message in messages {
      if (message.mlsSequence ?? 0) > 0 {
        sequenced.append(message)
      } else {
        unsequenced.append(message)
      }
    }

    sequenced.sort { lhs, rhs in
      let lhsSequence = lhs.mlsSequence ?? 0
      let rhsSequence = rhs.mlsSequence ?? 0
      if lhsSequence != rhsSequence { return lhsSequence < rhsSequence }
      return lhs.id < rhs.id
    }
    guard !unsequenced.isEmpty else { return sequenced }

    unsequenced.sort { lhs, rhs in
      if lhs.sentAt != rhs.sentAt { return lhs.sentAt < rhs.sentAt }
      return lhs.id < rhs.id
    }

    var result: [MLSMessageAdapter] = []
    result.reserveCapacity(messages.count)
    var nextSequencedIndex = 0
    for row in unsequenced {
      while
        nextSequencedIndex < sequenced.count,
        sequenced[nextSequencedIndex].sentAt <= row.sentAt
      {
        result.append(sequenced[nextSequencedIndex])
        nextSequencedIndex += 1
      }
      result.append(row)
    }
    result.append(contentsOf: sequenced[nextSequencedIndex...])
    return result
  }

  var processingError: String? {
    metadata.processingError
  }

  var processingAttempts: Int? {
    metadata.processingAttempts
  }

  var validationFailureReason: String? {
    metadata.validationFailureReason
  }

  var canEdit: Bool {
    isFromCurrentUser && !isSystemMessage && !isTombstone && embed == nil && isServerConfirmed
  }

  var canUnsend: Bool {
    isFromCurrentUser && !isSystemMessage && !isTombstone && isServerConfirmed
  }

  var canReply: Bool {
    !isSystemMessage && !isTombstone && isDecryptedAndValid && isServerConfirmed
  }

  /// Any confirmed message, from any sender, can be erased for this account only.
  /// Locally failed or waiting pending sends (`pending:` prefix) can also be discarded.
  var canDeleteForMe: Bool {
    guard !isSystemMessage, !isTombstone else { return false }
    if isServerConfirmed { return true }
    guard id.hasPrefix(PendingMLSSend.idPrefix) else { return false }
    switch sendState {
    case .failed, .waitingForPeer:
      return true
    case .sending, .retrying, .sent, .delivered, .read:
      return false
    }
  }

  private var isServerConfirmed: Bool {
    guard !id.hasPrefix(PendingMLSSend.idPrefix) else { return false }
    switch sendState {
    case .sent, .delivered, .read:
      return true
    case .sending, .retrying, .waitingForPeer, .failed:
      return false
    }
  }

  var isEdited: Bool { metadata.isEdited }

  var editedAt: Date? { metadata.editedAt }

  var isTombstone: Bool { metadata.isTombstone }

  var deletedAt: Date? { metadata.deletedAt }

  var isCollapsedByLocalBlock: Bool { metadata.isCollapsedByLocalBlock }

  static func dateFromUnixMilliseconds(_ milliseconds: Int64?) -> Date? {
    guard let milliseconds else { return nil }
    return Date(timeIntervalSince1970: Double(milliseconds) / 1_000)
  }

  /// True if the message has valid decrypted content and is not a placeholder/error state
  /// Used by UI to suppress reaction display for undecryptable messages
  var isDecryptedAndValid: Bool {
    // A message is valid if it has non-empty text or an attachment embed and no processing errors
    (!text.isEmpty || metadata.embed != nil) && processingError == nil && validationFailureReason == nil
  }

  var hasReadableContent: Bool { isDecryptedAndValid }

  var mlsReactions: [MLSMessageReaction] {
    reactionsList
  }

  var debugInfo: MLSMessageDebugInfo? {
    guard processingError != nil || validationFailureReason != nil else { return nil }
    return MLSMessageDebugInfo(
      messageID: id,
      conversationID: metadata.convoID,
      senderDID: metadata.senderDID,
      sentAt: metadata.sentAt,
      epoch: metadata.epoch,
      sequence: metadata.sequence,
      processingError: metadata.processingError,
      processingAttempts: metadata.processingAttempts,
      validationFailureReason: metadata.validationFailureReason
    )
  }

  // MARK: - UnifiedChatMessage

  var id: String { metadata.id }
  var conversationID: String { metadata.convoID }

  var text: String {
    guard metadata.namesSender else { return metadata.text }
    let name =
      isFromCurrentUser
      ? String(localized: "You")
      : senderDisplayName ?? MLSCredentialBinding.credentialRootDID(senderID)
    return String(
      localized: "\(name): \(metadata.text)",
      comment: "Encrypted chat status line. %1$@ is the name of the person it is about, %2$@ is what happened."
    )
  }

  /// The row's text, without the sender's name a status line is shown with.
  var storedText: String { metadata.text }

  var contentSignature: String {
    backing.renderSignature.withLock { cached in
      let signature = cached ?? UnifiedChatRenderSignature.makeSignature(for: self)
      cached = signature
      return signature
    }
  }

  var isSystemMessage: Bool { metadata.isSystemMessage }

  var senderID: String { metadata.senderDID }

  var senderDisplayName: String? {
    if let name = senderProfile?.displayName, !name.isEmpty {
      return name
    }

    if let handle = senderProfile?.handle, !handle.isEmpty {
      return handle
    }

    return nil
  }

  var senderAvatarURL: URL? {
    senderProfile?.avatarURL
  }

  var sentAt: Date {
    metadata.sentAt
  }

  var reactions: [UnifiedReaction] {
    cachedUnifiedReactions
  }

  var embed: UnifiedEmbed? {
    cachedUnifiedEmbed
  }

  var replyContext: UnifiedMessageReplyContext? {
    backing.replyContext
  }

  var sendState: MessageSendState { currentSendState }

  private static func makeUnifiedReactions(
    _ reactionsList: [MLSMessageReaction],
    messageID: String,
    currentUserDID: String
  ) -> [UnifiedReaction] {
    guard !reactionsList.isEmpty else { return [] }
    return reactionsList.map { reaction in
      UnifiedReaction(
        messageID: messageID,
        emoji: reaction.reaction,
        senderDID: reaction.senderDID,
        isFromCurrentUser: MLSCredentialBinding.isSameAccount(reaction.senderDID, as: currentUserDID),
        reactedAt: reaction.reactedAt
      )
    }
  }

  // MARK: - Hashable

  func hash(into hasher: inout Hasher) {
    hasher.combine(id)
  }

  static func == (lhs: MLSMessageAdapter, rhs: MLSMessageAdapter) -> Bool {
    if lhs.backing === rhs.backing { return lhs.mentionRoster == rhs.mentionRoster }
    return lhs.mentionRoster == rhs.mentionRoster && lhs.metadata == rhs.metadata
      && lhs.diffableID == rhs.diffableID
      && lhs.currentUserDID == rhs.currentUserDID
      && lhs.senderProfile == rhs.senderProfile
      && lhs.reactionsList == rhs.reactionsList
      && lhs.replyContext == rhs.replyContext
      && lhs.sendState == rhs.sendState
  }

  // MARK: - Embed Conversion

  static func convertEmbedStatic(_ embed: MLSEmbedData?) -> UnifiedEmbed? {
    guard let embed else { return nil }
    switch embed {
    case .link(let link):
      guard let url = URL(string: link.url) else { return nil }
      let thumbURL = ChatEmbedMediaPolicy.loadableURL(from: link.thumbnailURL)
      return .link(
        LinkEmbedData(
          url: url,
          title: link.title,
          description: link.description,
          thumbnailURL: thumbURL
        )
      )
    case .gif(let gif):
      guard let url = URL(string: gif.mp4URL) else { return nil }
      let previewURL = ChatEmbedMediaPolicy.loadableURL(from: gif.thumbnailURL)
      return .gif(
        GIFEmbedData(
          url: url,
          previewURL: previewURL,
          width: gif.width,
          height: gif.height
        )
      )
    case .post(let post):
      return .post(
        PostEmbedData(
          uri: post.uri,
          cid: post.cid ?? "",
          authorDID: post.authorDid,
          authorHandle: post.authorHandle,
          text: post.text
        )
      )
    case .image(let imageEmbed):
      return convertImageEmbedStatic(imageEmbed)
    case .audio(let audioEmbed):
      return convertAudioEmbedStatic(audioEmbed)
    case .groupInvitation(let reference):
      return .groupInvitation(reference)
    case .unknown:
      return nil
    }
  }

  private static func convertImageEmbedStatic(_ imageEmbed: MLSImageEmbed) -> UnifiedEmbed {
    .image(
      ImageEmbedData(
        blobId: imageEmbed.blobId,
        key: imageEmbed.key,
        iv: imageEmbed.iv,
        sha256: imageEmbed.sha256,
        contentType: imageEmbed.contentType,
        size: imageEmbed.size,
        width: imageEmbed.width,
        height: imageEmbed.height,
        altText: imageEmbed.altText,
        blurhash: imageEmbed.blurhash
      )
    )
  }

  private static func convertAudioEmbedStatic(_ audioEmbed: MLSAudioEmbed) -> UnifiedEmbed {
    .audio(
      AudioEmbedData(
        blobId: audioEmbed.blobId,
        key: audioEmbed.key,
        iv: audioEmbed.iv,
        sha256: audioEmbed.sha256,
        contentType: audioEmbed.contentType,
        size: audioEmbed.size,
        durationMs: audioEmbed.durationMs,
        waveform: audioEmbed.waveform,
        transcript: audioEmbed.transcript
      )
    )
  }
}
