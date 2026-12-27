import Foundation
import os
import Petrel

private final class RenderSignatureBox: Sendable {
  let value = OSAllocatedUnfairLock<String?>(initialState: nil)
}

extension ChatBskyConvoDefs.MessageView {
  /// The message and post lexicons share rich-text facets. Let Petrel render the
  /// supplied links, mentions and tags before inferring anything else.
  fileprivate var attributedBody: AttributedString {
    AppBskyFeedPost(
      text: text,
      facets: facets,
      createdAt: sentAt
    ).facetsAsAttributedString
  }
}

/// Adapter that conforms ChatBskyConvoDefs.MessageView and SystemMessageView to UnifiedChatMessage
struct BlueskyMessageAdapter: UnifiedChatMessage {
  let messageView: ChatBskyConvoDefs.MessageView?
  let systemMessageView: ChatBskyConvoDefs.SystemMessageView?
  let systemEvent: UnifiedSystemEvent?
  let systemGroupEvents: [UnifiedSystemEvent]?
  let isSystemGroup: Bool
  let isExpanded: Bool
  let currentUserDID: String
  let senderProfile: ChatBskyActorDefs.ProfileViewBasic?
  let reactions: [UnifiedReaction]
  let replyContext: UnifiedMessageReplyContext?
  let embed: UnifiedEmbed?
  let diffableID: String
  let sendState: MessageSendState
  private let customID: String?
  private let customSentAt: Date?
  private let customText: String?
  private let customSenderID: String?
  private let cachedRenderSignature = RenderSignatureBox()
  // Copies share the immutable message's render result, never another account's or revision's facets.
  private let cachedAttributedText = OSAllocatedUnfairLock<AttributedString?>(initialState: nil)

  // MARK: - Initializers

  /// Initialize from standard user message
  init(
    messageView: ChatBskyConvoDefs.MessageView,
    currentUserDID: String,
    senderProfile: ChatBskyActorDefs.ProfileViewBasic? = nil,
    reactions: [ChatBskyConvoDefs.ReactionView] = [],
    diffableID: String? = nil,
    sendState: MessageSendState = .sent
  ) {
    self.messageView = messageView
    self.systemMessageView = nil
    self.systemEvent = nil
    self.systemGroupEvents = nil
    self.isSystemGroup = false
    self.isExpanded = false
    self.currentUserDID = currentUserDID
    self.senderProfile = senderProfile
    self.reactions = Self.makeReactions(
      from: reactions,
      messageID: messageView.id,
      currentUserDID: currentUserDID
    )
    self.replyContext = Self.makeReplyContext(from: messageView.replyTo)
    self.customID = nil
    if let convertedEmbed = messageView.embed.flatMap({ Self.convertEmbed($0) }) {
      self.embed = convertedEmbed
    } else if let inviteURL = MLSGroupInviteLinkDetector.extractInviteLinkURL(from: messageView) {
      self.embed = .encryptedGroupInviteLink(urlString: inviteURL)
    } else {
      self.embed = nil
    }
    self.diffableID = diffableID ?? messageView.id
    self.sendState = sendState
    self.customSentAt = nil
    self.customText = nil
    self.customSenderID = nil
  }

  /// Initialize an optimistic pending/failed user message before server confirmation
  init(
    pendingID: String,
    text: String,
    currentUserDID: String,
    senderProfile: ChatBskyActorDefs.ProfileViewBasic? = nil,
    sentAt: Date = Date(),
    sendState: MessageSendState = .sending,
    embed: UnifiedEmbed? = nil,
    replyContext: UnifiedMessageReplyContext? = nil
  ) {
    self.messageView = nil
    self.systemMessageView = nil
    self.systemEvent = nil
    self.systemGroupEvents = nil
    self.isSystemGroup = false
    self.isExpanded = false
    self.currentUserDID = currentUserDID
    self.senderProfile = senderProfile
    self.reactions = []
    self.replyContext = replyContext
    self.customID = pendingID
    if let embed {
      self.embed = embed
    } else if let inviteURL = MLSGroupInviteLinkDetector.extractInviteLinkURL(facets: nil, text: text) {
      self.embed = .encryptedGroupInviteLink(urlString: inviteURL)
    } else {
      self.embed = nil
    }
    self.diffableID = pendingID
    self.sendState = sendState
    self.customSentAt = sentAt
    self.customText = text
    self.customSenderID = currentUserDID
  }

  /// Initialize from single system message
  init(
    systemMessageView: ChatBskyConvoDefs.SystemMessageView,
    relatedProfiles: [String: ChatBskyActorDefs.ProfileViewBasic] = [:]
  ) {
    self.messageView = nil
    self.systemMessageView = systemMessageView
    let event = Self.parseSystemEvent(systemMessageView: systemMessageView, relatedProfiles: relatedProfiles)
    self.systemEvent = event
    self.systemGroupEvents = nil
    self.isSystemGroup = false
    self.isExpanded = false
    self.currentUserDID = ""
    self.senderProfile = nil
    self.reactions = []
    self.replyContext = nil
    self.customID = systemMessageView.id
    self.embed = nil
    self.diffableID = systemMessageView.id
    self.sendState = .sent
    self.customSentAt = systemMessageView.sentAt.date
    self.customText = nil
    self.customSenderID = nil
  }

  /// Initialize from collapsed/expanded system group
  init(
    systemGroupEvents: [UnifiedSystemEvent],
    groupID: String,
    isExpanded: Bool
  ) {
    self.messageView = nil
    self.systemMessageView = nil
    self.systemEvent = nil
    self.systemGroupEvents = systemGroupEvents
    self.isSystemGroup = true
    self.isExpanded = isExpanded
    self.currentUserDID = ""
    self.senderProfile = nil
    self.reactions = []
    self.replyContext = nil
    self.customID = groupID
    self.embed = nil
    self.diffableID = groupID
    self.sendState = .sent
    self.customSentAt = systemGroupEvents.first?.sentAt ?? Date()
    self.customText = nil
    self.customSenderID = nil
  }

  // MARK: - UnifiedChatMessage

  var id: String {
    customID ?? messageView?.id ?? UUID().uuidString
  }

  var text: String {
    if isSystemGroup, let events = systemGroupEvents {
      return String(
        localized: "\(events.count) chat updates",
        comment: "Summary pill for grouped system events in a chat conversation. %lld is the number of updates."
      )
    }
    if let event = systemEvent {
      return event.messageText
    }
    return customText ?? messageView?.text ?? ""
  }

  var renderSignature: String {
    cachedRenderSignature.value.withLock { cached in
      if let cached { return cached }
      var signature = UnifiedChatRenderSignature.makeSignature(for: self)
      if let facets = messageView?.facets, !facets.isEmpty {
        signature += "|facets:\(facets.hashValue)"
      }
      cached = signature
      return signature
    }
  }

  var isSystemMessage: Bool {
    systemMessageView != nil || isSystemGroup || systemEvent != nil
  }

  private static func makeReplyContext(
    from replyTo: ChatBskyConvoDefs.MessageViewReplyToUnion?
  ) -> UnifiedMessageReplyContext? {
    guard let replyTo else { return nil }
    switch replyTo {
    case .chatBskyConvoDefsMessageView(let refView):
      let senderDID = refView.sender.did.didString()
      return UnifiedMessageReplyContext(
        kind: .message(
          id: refView.id,
          senderDID: senderDID,
          senderDisplayName: nil,
          text: refView.text
        ),
        referencedMessageID: refView.id,
        senderDisplayName: nil,
        previewText: refView.text,
        isTappable: true
      )
    case .chatBskyConvoDefsDeletedMessageView:
      return UnifiedMessageReplyContext(
        kind: .deleted,
        referencedMessageID: nil,
        senderDisplayName: nil,
        previewText: String(localized: "Deleted message", comment: "Reply preview placeholder when the referenced message was deleted"),
        isTappable: false
      )
    case .chatBskyConvoDefsMessageBeforeUserJoinedGroupView:
      return UnifiedMessageReplyContext(
        kind: .beforeUserJoined,
        referencedMessageID: nil,
        senderDisplayName: nil,
        previewText: String(localized: "Message sent before you joined", comment: "Reply preview placeholder when the referenced message was sent before joining the group"),
        isTappable: false
      )
    case .unexpected:
      let unsupported = String(localized: "Unsupported message", comment: "Placeholder for a chat message with an unsupported schema")
      return UnifiedMessageReplyContext(
        kind: .unexpected(unsupported),
        referencedMessageID: nil,
        senderDisplayName: nil,
        previewText: unsupported,
        isTappable: false
      )
    }
  }
  var attributedText: AttributedString {
    if isSystemMessage {
      return AttributedString(text)
    }
    guard let messageView,
      let facets = messageView.facets, !facets.isEmpty
    else {
      return ChatTextRenderer.attributedString(for: text)
    }

    return cachedAttributedText.withLock { cached in
      if let cached {
        return cached
      }
      var result = messageView.attributedBody
      Self.addUnmarkedLinks(in: messageView.text, excluding: facets, to: &result)
      cached = result
      return result
    }
  }

  var senderID: String {
    customSenderID ?? messageView?.sender.did.didString() ?? ""
  }

  var senderDisplayName: String? {
    if isSystemMessage { return nil }
    if let profileName = senderProfile?.displayName, !profileName.isEmpty {
      return profileName
    }

    if let profileHandle = senderProfile?.handle.description, !profileHandle.isEmpty {
      return profileHandle
    }

    return nil
  }

  var senderAvatarURL: URL? {
    if isSystemMessage { return nil }
    return senderProfile?.finalAvatarURL()
  }

  var sentAt: Date {
    customSentAt ?? messageView?.sentAt.date ?? Date()
  }

  var isFromCurrentUser: Bool {
    if isSystemMessage { return false }
    return senderID == currentUserDID
  }

  /// Built from the server's MessageView, so `id` is the server's message ID.
  /// An optimistic send's `id` stays a local `pending-` placeholder until then.
  private var isServerConfirmed: Bool { messageView != nil }

  var canReply: Bool { isServerConfirmed }

  var canReact: Bool { isServerConfirmed }

  var canDeleteForMe: Bool {
    if isServerConfirmed { return true }
    // A failed send is neither queued nor in flight, so discarding its row is final.
    if case .failed = sendState { return true }
    return false
  }

  private static func makeReactions(
    from reactionViews: [ChatBskyConvoDefs.ReactionView],
    messageID: String,
    currentUserDID: String
  ) -> [UnifiedReaction] {
    guard !reactionViews.isEmpty else { return [] }
    return reactionViews.map { reaction in
      let reactorDID = reaction.sender.did.didString()
      return UnifiedReaction(
        messageID: messageID,
        emoji: reaction.value,
        senderDID: reactorDID,
        isFromCurrentUser: reactorDID == currentUserDID,
        reactedAt: nil
      )
    }
  }

  // MARK: - Hashable

  func hash(into hasher: inout Hasher) {
    hasher.combine(currentUserDID)
    hasher.combine(messageView?.facets)
    hasher.combine(diffableID)
    hasher.combine(id)
    hasher.combine(isExpanded)
    hasher.combine(isSystemGroup)
    hasher.combine(sendState)
  }

  static func == (lhs: BlueskyMessageAdapter, rhs: BlueskyMessageAdapter) -> Bool {
    guard lhs.currentUserDID == rhs.currentUserDID,
      lhs.diffableID == rhs.diffableID,
      lhs.id == rhs.id,
      lhs.text == rhs.text,
      lhs.messageView?.facets == rhs.messageView?.facets
    else { return false }
    return lhs.isExpanded == rhs.isExpanded
      && lhs.isSystemGroup == rhs.isSystemGroup
      && lhs.reactions == rhs.reactions
      && lhs.replyContext == rhs.replyContext
      && lhs.sendState == rhs.sendState && lhs.embed == rhs.embed
  }

  // MARK: - System Event Parsing

  static func parseSystemEvent(
    systemMessageView: ChatBskyConvoDefs.SystemMessageView,
    relatedProfiles: [String: ChatBskyActorDefs.ProfileViewBasic]
  ) -> UnifiedSystemEvent {
    let sentAt = systemMessageView.sentAt.date
    let id = systemMessageView.id

    func name(for did: DID) -> String {
      let didStr = did.didString()
      if let profile = relatedProfiles[didStr] {
        if let displayName = profile.displayName, !displayName.isEmpty {
          return displayName
        }
        return "@\(profile.handle.description)"
      }
      return String(localized: "Someone", comment: "Fallback name when a chat participant's profile is unavailable")
    }

    switch systemMessageView.data {
    case .chatBskyConvoDefsSystemMessageDataAddMember(let data):
      let memberName = name(for: data.member.did)
      let roleStr = data.role.rawValue
      let text = roleStr == "admin"
        ? String(localized: "\(memberName) was added as an admin", comment: "System message when a member is added to a group as admin. %@ is the member's name.")
        : String(localized: "\(memberName) was added to the group", comment: "System message when a member is added to a group. %@ is the member's name.")
      return UnifiedSystemEvent(
        id: id,
        kind: .memberAdded(memberDID: data.member.did.didString(), role: roleStr),
        sentAt: sentAt,
        messageText: text,
        iconName: "person.badge.plus",
        referencedDIDs: [data.member.did.didString()],
        referencedNames: [data.member.did.didString(): memberName]
      )

    case .chatBskyConvoDefsSystemMessageDataRemoveMember(let data):
      let memberName = name(for: data.member.did)
      let removerName = name(for: data.removedBy.did)
      let text = data.member.did == data.removedBy.did
        ? String(localized: "\(memberName) left the group", comment: "System message when a member leaves a group chat. %@ is the member's name.")
        : String(localized: "\(removerName) removed \(memberName)", comment: "System message when one member removes another from a group. %1$@ is the remover's name, %2$@ is the removed member's name.")
      return UnifiedSystemEvent(
        id: id,
        kind: .memberRemoved(memberDID: data.member.did.didString(), removedByDID: data.removedBy.did.didString()),
        sentAt: sentAt,
        messageText: text,
        iconName: "person.badge.minus",
        referencedDIDs: [data.member.did.didString(), data.removedBy.did.didString()],
        referencedNames: [
          data.member.did.didString(): memberName,
          data.removedBy.did.didString(): removerName
        ]
      )

    case .chatBskyConvoDefsSystemMessageDataMemberJoin(let data):
      let memberName = name(for: data.member.did)
      return UnifiedSystemEvent(
        id: id,
        kind: .memberJoined(memberDID: data.member.did.didString(), role: data.role.rawValue),
        sentAt: sentAt,
        messageText: String(localized: "\(memberName) joined the group", comment: "System message when a member joins a group chat. %@ is the member's name."),
        iconName: "person.badge.plus",
        referencedDIDs: [data.member.did.didString()],
        referencedNames: [data.member.did.didString(): memberName]
      )

    case .chatBskyConvoDefsSystemMessageDataMemberLeave(let data):
      let memberName = name(for: data.member.did)
      return UnifiedSystemEvent(
        id: id,
        kind: .memberLeave(memberDID: data.member.did.didString()),
        sentAt: sentAt,
        messageText: String(localized: "\(memberName) left the group"),
        iconName: "person.badge.minus",
        referencedDIDs: [data.member.did.didString()],
        referencedNames: [data.member.did.didString(): memberName]
      )

    case .chatBskyConvoDefsSystemMessageDataLockConvo(let data):
      let lockerName = name(for: data.lockedBy.did)
      return UnifiedSystemEvent(
        id: id,
        kind: .convoLocked(byDID: data.lockedBy.did.didString()),
        sentAt: sentAt,
        messageText: String(localized: "\(lockerName) locked the chat", comment: "System message when an admin locks a group chat. %@ is the admin's name."),
        iconName: "lock.fill",
        referencedDIDs: [data.lockedBy.did.didString()],
        referencedNames: [data.lockedBy.did.didString(): lockerName]
      )

    case .chatBskyConvoDefsSystemMessageDataUnlockConvo(let data):
      let unlockerName = name(for: data.unlockedBy.did)
      return UnifiedSystemEvent(
        id: id,
        kind: .convoUnlocked(byDID: data.unlockedBy.did.didString()),
        sentAt: sentAt,
        messageText: String(localized: "\(unlockerName) unlocked the chat", comment: "System message when an admin unlocks a group chat. %@ is the admin's name."),
        iconName: "lock.open.fill",
        referencedDIDs: [data.unlockedBy.did.didString()],
        referencedNames: [data.unlockedBy.did.didString(): unlockerName]
      )

    case .chatBskyConvoDefsSystemMessageDataLockConvoPermanently(let data):
      let enderName = name(for: data.lockedBy.did)
      return UnifiedSystemEvent(
        id: id,
        kind: .convoEnded(byDID: data.lockedBy.did.didString()),
        sentAt: sentAt,
        messageText: String(localized: "\(enderName) ended the chat", comment: "System message when an admin permanently closes a group chat. %@ is the admin's name."),
        iconName: "lock.slash.fill",
        referencedDIDs: [data.lockedBy.did.didString()],
        referencedNames: [data.lockedBy.did.didString(): enderName]
      )

    case .chatBskyConvoDefsSystemMessageDataEditGroup(let data):
      let text: String
      if let newName = data.newName, !newName.isEmpty {
        text = String(localized: "Group name changed to “\(newName)”", comment: "System message when a group chat is renamed. %@ is the new group name.")
      } else {
        text = String(localized: "Group name was updated", comment: "System message when a group chat name is cleared or updated")
      }
      return UnifiedSystemEvent(
        id: id,
        kind: .groupEdited(oldName: data.oldName, newName: data.newName),
        sentAt: sentAt,
        messageText: text,
        iconName: "pencil",
        referencedDIDs: [],
        referencedNames: [:]
      )

    case .chatBskyConvoDefsSystemMessageDataCreateJoinLink:
      return UnifiedSystemEvent(
        id: id,
        kind: .joinLinkCreated,
        sentAt: sentAt,
        messageText: String(localized: "Invite link created", comment: "System message when a group invite link is created"),
        iconName: "link.badge.plus"
      )

    case .chatBskyConvoDefsSystemMessageDataEditJoinLink:
      return UnifiedSystemEvent(
        id: id,
        kind: .joinLinkEdited,
        sentAt: sentAt,
        messageText: String(localized: "Invite link updated", comment: "System message when a group invite link is modified"),
        iconName: "link"
      )

    case .chatBskyConvoDefsSystemMessageDataEnableJoinLink:
      return UnifiedSystemEvent(
        id: id,
        kind: .joinLinkEnabled,
        sentAt: sentAt,
        messageText: String(localized: "Invite link enabled", comment: "System message when a group invite link is enabled"),
        iconName: "link"
      )

    case .chatBskyConvoDefsSystemMessageDataDisableJoinLink:
      return UnifiedSystemEvent(
        id: id,
        kind: .joinLinkDisabled,
        sentAt: sentAt,
        messageText: String(localized: "Invite link disabled", comment: "System message when a group invite link is disabled"),
        iconName: "link"
      )

    case .unexpected:
      let chatUpdated = String(localized: "Chat updated", comment: "Fallback system message when an unrecognized group chat event occurs")
      return UnifiedSystemEvent(
        id: id,
        kind: .generic(chatUpdated),
        sentAt: sentAt,
        messageText: chatUpdated,
        iconName: "info.circle"
      )
    }
  }

  // MARK: - Embed Conversion

  private static func convertEmbed(_ embedUnion: ChatBskyConvoDefs.MessageViewEmbedUnion) -> UnifiedEmbed? {
    switch embedUnion {
    case .appBskyEmbedRecordView(let recordView):
      return convertRecord(recordView.record)
    case .chatBskyEmbedJoinLinkView(let joinLinkView):
      return convertJoinLink(joinLinkView.joinLinkPreview)
    case .unexpected:
      return nil
    }
  }

  private static func convertJoinLink(
    _ preview: ChatBskyEmbedJoinLink.ViewJoinLinkPreviewUnion
  ) -> UnifiedEmbed {
    switch preview {
    case .chatBskyGroupDefsJoinLinkPreviewView(let view):
      return .groupInvite(
        .preview(
          name: view.name,
          memberCount: view.memberCount,
          memberLimit: view.memberLimit,
          code: view.code
        )
      )
    case .chatBskyGroupDefsDisabledJoinLinkPreviewView(let view):
      return .groupInvite(.unavailable(code: view.code))
    case .chatBskyGroupDefsInvalidJoinLinkPreviewView(let view):
      return .groupInvite(.unavailable(code: view.code))
    case .unexpected:
      // Open union with unstable schemas: treat unknown members as unavailable
      // rather than dropping the embed (isKnownJoinLinkPreview pattern).
      return .groupInvite(.unavailable(code: nil))
    }
  }

  private static func convertRecord(_ recordUnion: AppBskyEmbedRecord.ViewRecordUnion?) -> UnifiedEmbed? {

    switch recordUnion {
    case .appBskyEmbedRecordViewRecord(let record):
      return .blueskyRecord(
        recordData: BlueskyRecordEmbedData(
          uri: record.uri.uriString(),
          cid: record.cid.string
        )
      )
    default:
      return nil
    }
  }
}

/// Groups consecutive same-day system messages in Bluesky chat streams
enum BlueskySystemMessageGrouper {
  static func group(
    messages: [BlueskyMessageAdapter],
    expandedGroupIDs: Set<String> = []
  ) -> [BlueskyMessageAdapter] {
    var result: [BlueskyMessageAdapter] = []
    var currentSystemCluster: [BlueskyMessageAdapter] = []
    var currentClusterDate: Date? = nil

    func flushCluster() {
      guard !currentSystemCluster.isEmpty else { return }
      if currentSystemCluster.count < 4 {
        result.append(contentsOf: currentSystemCluster)
      } else {
        // Stable group ID based on first event in cluster
        let firstEvent = currentSystemCluster[0]
        let stableGroupID = "sysgroup_\(firstEvent.id)"
        let events = currentSystemCluster.compactMap { $0.systemEvent }
        let isExpanded = expandedGroupIDs.contains(stableGroupID)

        // Group header
        result.append(BlueskyMessageAdapter(
          systemGroupEvents: events,
          groupID: stableGroupID,
          isExpanded: isExpanded
        ))

        // If expanded, also include the individual items below the header
        if isExpanded {
          result.append(contentsOf: currentSystemCluster)
        }
      }
      currentSystemCluster.removeAll()
      currentClusterDate = nil
    }

    let calendar = Calendar.current

    for item in messages {
      if item.isSystemMessage && !item.isSystemGroup {
        if let clusterDate = currentClusterDate {
          if calendar.isDate(clusterDate, inSameDayAs: item.sentAt) {
            currentSystemCluster.append(item)
          } else {
            flushCluster()
            currentClusterDate = item.sentAt
            currentSystemCluster.append(item)
          }
        } else {
          currentClusterDate = item.sentAt
          currentSystemCluster.append(item)
        }
      } else {
        flushCluster()
        result.append(item)
      }
    }

    flushCluster()
    return result
  }
}
