#if os(iOS)
  import CatbirdMLSCore
  import Foundation
  import Petrel

  /// A person or group a post can be sent to from the share sheet: a Bluesky chat, an
  /// encrypted chat, or someone found by search who has no chat with this account yet.
  struct PostShareTarget: Identifiable, Equatable {
    enum Route: Hashable, Sendable {
      case bluesky(conversationID: String)
      case encrypted(conversationID: String)
      /// A Bluesky chat is looked up or created for this person when the post is sent.
      case person(did: String)
    }

    enum Avatar: Equatable {
      case person(url: URL?, displayName: String?, handle: String?, did: String, labels: [ComAtprotoLabelDefs.Label]?)
      case group([MLSParticipantViewModel], imageData: Data?)
    }

    let route: Route
    let title: String
    let subtitle: String?
    let avatar: Avatar
    /// Newest message date. Orders encrypted chats among Bluesky chats.
    let lastActivity: Date?
    /// Names and handles that search matches, besides the title.
    let searchTerms: [String]
    /// The other person in a direct Bluesky chat, so search doesn't list them twice.
    var directRecipientDID: String?
    /// Why nothing can be sent here now, or nil when it can.
    var unavailableReason: String?

    var id: Route { route }

    var isEncrypted: Bool {
      if case .encrypted = route { return true }
      return false
    }

    var isAvailable: Bool { unavailableReason == nil }

    var accessibilityLabel: String {
      guard isEncrypted else { return title }
      return String(
        localized: "\(title), encrypted chat",
        comment: "VoiceOver label for an encrypted chat in the share sheet (%@ = chat name)")
    }

    func matches(_ query: String) -> Bool {
      let term = Self.searchTerm(query)
      guard !term.isEmpty else { return true }
      return title.localizedCaseInsensitiveContains(term)
        || searchTerms.contains { $0.localizedCaseInsensitiveContains(term) }
    }

    static func searchTerm(_ query: String) -> String {
      var term = query.trimmingCharacters(in: .whitespacesAndNewlines)
      if term.hasPrefix("@") { term.removeFirst() }
      return term
    }
  }

  // MARK: - Mapping

  extension PostShareTarget {
    init(conversation: ChatBskyConvoDefs.ConvoView, currentUserDID: String) {
      let others = conversation.displayMembersExcludingCurrentUser(currentUserDID: currentUserDID)
      route = .bluesky(conversationID: conversation.id)
      title = conversation.displayTitle(currentUserDID: currentUserDID)
      subtitle = conversation.displaySubtitle(currentUserDID: currentUserDID)
      lastActivity = UnifiedConversation.bluesky(conversation).lastActivityDate
      searchTerms = others.flatMap { [$0.chatDisplayName, $0.handle.description] }

      if !conversation.isGroupConversation,
        let member = conversation.directDisplayMember(currentUserDID: currentUserDID)
      {
        avatar = .person(
          url: member.finalAvatarURL(),
          displayName: member.displayName,
          handle: member.handle.description,
          did: member.did.didString(),
          labels: member.labels
        )
        directRecipientDID = member.did.didString()
        if member.isDeletedBlueskyChatAccount { unavailableReason = Self.cannotMessageReason }
      } else {
        avatar = .group(
          others.map {
            MLSParticipantViewModel(
              id: $0.did.didString(),
              handle: $0.handle.description,
              displayName: $0.displayName,
              avatarURL: $0.finalAvatarURL()
            )
          },
          imageData: nil
        )
      }

      if conversation.isLockedForSending {
        unavailableReason = String(
          localized: "This chat is locked",
          comment: "Share sheet: reason a locked group chat can’t receive a post")
      } else if conversation.moderationBlockState(currentUserDID: currentUserDID).isBlocked
        || !PostSharePolicy.canSend(to: conversation, account: currentUserDID)
      {
        unavailableReason = Self.cannotMessageReason
      }
    }

    /// - Parameter participants: Everyone in the chat, this account included, or nil when they couldn't be read.
    init(
      encrypted conversation: MLSConversationModel,
      participants: [MLSParticipantViewModel]?,
      currentUserDID: String
    ) {
      let others = (participants ?? []).filter { !MLSCredentialBinding.isSameAccount($0.id, as: currentUserDID) }
      let names = others.map(Self.name)
      route = .encrypted(conversationID: conversation.conversationID)
      title = Self.encryptedTitle(conversation.title, names: names)
      subtitle =
        others.count > 1
        ? String(localized: "Encrypted group", comment: "Share sheet: under the name of an encrypted group")
        : String(localized: "Encrypted chat", comment: "Share sheet: under the name of a one-to-one encrypted chat")
      if others.count == 1, let other = others.first, conversation.avatarImageData == nil {
        avatar = .person(
          url: other.avatarURL,
          displayName: other.displayName,
          handle: other.handle,
          did: MLSCredentialBinding.credentialRootDID(other.id),
          labels: nil
        )
      } else {
        avatar = .group(others, imageData: conversation.avatarImageData)
      }
      lastActivity = conversation.lastMessageAt ?? conversation.updatedAt
      searchTerms = others.flatMap { [$0.displayName, $0.handle].compactMap(\.self) }
      if MLSConversationDataSource.isLocalAccountRemoved(
        members: participants?.map(\.id), currentUserDID: currentUserDID)
      {
        unavailableReason = Self.removedReason
      } else if participants != nil, others.isEmpty {
        unavailableReason = String(
          localized: "Nobody else has joined yet",
          comment: "Share sheet: reason an encrypted chat with no other members can’t receive a post")
      }
    }

    init(person profile: AppBskyActorDefs.ProfileViewBasic) {
      let handle = profile.handle.description
      let name = profile.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      route = .person(did: profile.did.didString())
      title = name.isEmpty ? "@\(handle)" : name
      subtitle = name.isEmpty ? nil : "@\(handle)"
      avatar = .person(
        url: profile.finalAvatarURL(),
        displayName: profile.displayName,
        handle: handle,
        did: profile.did.didString(),
        labels: profile.labels
      )
      lastActivity = nil
      searchTerms = [handle]
      directRecipientDID = profile.did.didString()
      if !ShareRecipientSelectionModel.canMessage(profile) { unavailableReason = Self.cannotMessageReason }
    }

    static var removedReason: String {
      String(
        localized: "You’re no longer in this chat",
        comment: "Share sheet: reason an encrypted chat this account was removed from can’t receive a post")
    }

    static var requestReason: String {
      String(
        localized: "Sent you a chat request",
        comment: "Share sheet: reason someone whose chat request hasn’t been answered can’t receive a post")
    }

    private static var cannotMessageReason: String {
      String(
        localized: "Can’t be messaged",
        comment: "Share sheet: reason a person can’t receive a Bluesky message from this account")
    }

    private static func name(_ participant: MLSParticipantViewModel) -> String {
      let name = participant.displayName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      return name.isEmpty ? "@\(participant.handle)" : name
    }

    private static func encryptedTitle(_ title: String?, names: [String]) -> String {
      let title = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      if !title.isEmpty { return title }
      guard !names.isEmpty else {
        return String(localized: "Encrypted Chat", comment: "Fallback title for an unnamed encrypted chat")
      }
      let shown = names.prefix(2).joined(separator: ", ")
      return names.count > 2 ? "\(shown) +\(names.count - 2)" : shown
    }
  }

  // MARK: - Ordering

  extension PostShareTarget {
    /// Puts encrypted chats in among Bluesky chats by newest message. Bluesky chats keep the
    /// order the server gave them.
    static func merged(bluesky: [PostShareTarget], encrypted: [PostShareTarget]) -> [PostShareTarget] {
      var remaining = encrypted.sorted { ($0.lastActivity ?? .distantPast) > ($1.lastActivity ?? .distantPast) }[...]
      var result: [PostShareTarget] = []
      result.reserveCapacity(bluesky.count + encrypted.count)
      for chat in bluesky {
        let date = chat.lastActivity ?? .distantPast
        while let next = remaining.first, (next.lastActivity ?? .distantPast) > date {
          result.append(next)
          remaining.removeFirst()
        }
        result.append(chat)
      }
      result.append(contentsOf: remaining)
      return result
    }
  }
#endif
