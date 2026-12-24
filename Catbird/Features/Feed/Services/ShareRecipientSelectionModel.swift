#if os(iOS)
  import Foundation
  import Observation
  import Petrel

  enum ShareRecipientError: LocalizedError {
    case unavailable, lookupFailed, accountChanged

    var errorDescription: String? {
      switch self {
      case .unavailable:
        String(
          localized: "This person can’t receive a Bluesky message from this account.",
          comment: "Error when the selected recipient cannot receive Bluesky chat messages")
      case .lookupFailed:
        String(
          localized: "Couldn’t load this chat. Please try again.",
          comment: "Error when resolving or creating a Bluesky chat conversation fails")
      case .accountChanged:
        String(
          localized: "Your account changed. Open sharing again from the account you want to use.",
          comment: "Error when the active account switches while sharing a post to chat")
      }
    }

    static func message(for error: Error) -> String {
      if let error = error as? ATProtoError<ChatBskyConvoGetConvoForMembers.Error> {
        switch error.error {
        case .accountSuspended, .blockedActor, .blockedSubject, .messagesDisabled, .notFollowedBySender:
          return ShareRecipientError.unavailable.localizedDescription
        case .recipientNotFound:
          return String(
            localized: "This account could not be found. Try another recipient.",
            comment: "Error when the chat recipient account does not exist")
        }
      }
      if let error = error as? ShareRecipientError { return error.localizedDescription }
      return ShareRecipientError.lookupFailed.localizedDescription
    }
  }

  /// Owns request identity separately from SwiftUI rendering. A cancelled or
  /// replaced request may finish, but it cannot publish recipients or navigate.
  @MainActor
  @Observable
  final class ShareRecipientSelectionModel {
    let accountDID: String
    let originSceneID: UUID
    private let isOriginValid: () -> Bool
    private let search: (String) async throws -> [AppBskyActorDefs.ProfileViewBasic]
    private let resolve: (String) async throws -> String
    private var searchGeneration = 0
    private var selectionGeneration = 0
    private var cancelled = false

    private(set) var searchResults: [AppBskyActorDefs.ProfileViewBasic] = []
    private(set) var isSearching = false
    private(set) var isSelecting = false
    private(set) var errorMessage: String?

    init(
      accountDID: String,
      originSceneID: UUID,
      isOriginValid: @escaping () -> Bool,
      search: @escaping (String) async throws -> [AppBskyActorDefs.ProfileViewBasic],
      resolve: @escaping (String) async throws -> String
    ) {
      self.accountDID = accountDID
      self.originSceneID = originSceneID
      self.isOriginValid = isOriginValid
      self.search = search
      self.resolve = resolve
    }

    var isCurrent: Bool { !cancelled && isOriginValid() }

    func cancel() {
      cancelled = true
      searchGeneration += 1
      selectionGeneration += 1
      searchResults = []
      isSearching = false
      isSelecting = false
    }

    func searchRecipients(_ text: String, debounce: Duration = .milliseconds(250)) async {
      searchGeneration += 1
      let generation = searchGeneration
      let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
      searchResults = []
      errorMessage = nil
      isSearching = false
      guard isCurrent, query.count >= 2 else { return }
      isSearching = true
      defer { if generation == searchGeneration { isSearching = false } }
      do {
        try await Task.sleep(for: debounce)
        guard isCurrent, !Task.isCancelled, generation == searchGeneration else { return }
        let results = try await search(query)
        guard isCurrent, !Task.isCancelled, generation == searchGeneration else { return }
        searchResults = results.filter { $0.did.didString() != self.accountDID }
      } catch {
        guard isCurrent, !Task.isCancelled, generation == searchGeneration,
          !(error is CancellationError)
        else { return }
        errorMessage = String(
          localized: "Couldn’t search for people. Please try again.",
          comment: "Error when searching for chat recipients fails")
      }
    }

    func select(recipientDID: String) async -> String? {
      guard isCurrent, !isSelecting, recipientDID != accountDID else { return nil }
      selectionGeneration += 1
      let generation = selectionGeneration
      isSelecting = true
      errorMessage = nil
      defer { if generation == selectionGeneration { isSelecting = false } }
      do {
        let convoId = try await resolve(recipientDID)
        guard isCurrent, !Task.isCancelled, generation == selectionGeneration else { return nil }
        return convoId
      } catch {
        guard isCurrent, !Task.isCancelled, generation == selectionGeneration,
          !(error is CancellationError)
        else { return nil }
        errorMessage = ShareRecipientError.message(for: error)
        return nil
      }
    }

    static func canMessage(_ profile: AppBskyActorDefs.ProfileViewBasic) -> Bool {
      guard profile.viewer?.blockedBy != true, profile.viewer?.blocking == nil,
        profile.viewer?.blockingByList == nil
      else { return false }
      switch profile.associated?.chat?.allowIncoming {
      case "all": return true
      case "following", nil: return profile.viewer?.followedBy != nil
      default: return false
      }
    }

    private static func cache(_ conversation: ChatBskyConvoDefs.ConvoView, in appState: AppState) {
      // Called synchronously only after the exact-auth response and active-account
      // guards. Keep recipient metadata ready for the destination's preview.
      let manager = appState.chatManager
      if let index = manager.conversations.firstIndex(where: { $0.id == conversation.id }) {
        manager.conversations[index] = conversation
      } else {
        manager.conversations.insert(conversation, at: 0)
      }
      manager.updateConversationsByStatus()
    }

    static func live(appState: AppState, sceneContext: SceneNavigationContext) -> ShareRecipientSelectionModel {
      let accountDID = appState.userDID
      let client = appState.atProtoClient
      // Capture this context, not a proxy for whichever window becomes active.
      let isOriginValid = {
        !sceneContext.isInvalidated && sceneContext.accountDID == accountDID
      }
      return ShareRecipientSelectionModel(
        accountDID: accountDID,
        originSceneID: sceneContext.sceneID,
        isOriginValid: isOriginValid,
        search: { query in
          guard let client, isOriginValid() else { throw ShareRecipientError.accountChanged }
          let continuity = await client.authContinuitySnapshot()
          guard continuity.did == accountDID else { throw ShareRecipientError.accountChanged }
          let result = try await client.performGeneratedRequestWithExactAuthContinuity(matching: continuity) {
            try await client.app.bsky.actor.searchActorsTypeahead(input: .init(q: query, limit: 10))
          }
          guard case .performed(let response) = result else { throw ShareRecipientError.accountChanged }
          guard (200...299).contains(response.responseCode), let data = response.data else {
            throw ShareRecipientError.lookupFailed
          }
          return data.actors
        },
        resolve: { recipientDID in
          guard let client, isOriginValid() else { throw ShareRecipientError.accountChanged }
          let continuity = await client.authContinuitySnapshot()
          guard continuity.did == accountDID else { throw ShareRecipientError.accountChanged }
          let members = try [DID(didString: accountDID), DID(didString: recipientDID)]
          let availability = try await client.performGeneratedRequestWithExactAuthContinuity(matching: continuity) {
            try await client.chat.bsky.convo.getConvoAvailability(input: .init(members: members))
          }
          try Task.checkCancellation()
          guard isOriginValid(),
            case .performed(let response) = availability
          else { throw ShareRecipientError.accountChanged }
          guard (200...299).contains(response.responseCode), let data = response.data else {
            throw ShareRecipientError.lookupFailed
          }
          guard data.canChat else { throw ShareRecipientError.unavailable }
          if let convo = data.convo {
            guard !convo.isLockedForSending else { throw ShareRecipientError.unavailable }
            cache(convo, in: appState)
            return convo.id
          }
          let creation = try await client.performGeneratedRequestWithExactAuthContinuity(matching: continuity) {
            try await client.chat.bsky.convo.getConvoForMembers(input: .init(members: members))
          }
          try Task.checkCancellation()
          guard isOriginValid(),
            case .performed(let created) = creation
          else { throw ShareRecipientError.accountChanged }
          guard (200...299).contains(created.responseCode), let convo = created.data?.convo else {
            throw ShareRecipientError.lookupFailed
          }
          guard !convo.isLockedForSending else { throw ShareRecipientError.unavailable }
          cache(convo, in: appState)
          return convo.id
        }
      )
    }
  }
#endif
