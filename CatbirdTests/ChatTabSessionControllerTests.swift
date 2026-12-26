import CatbirdMLSCore
import Foundation
import Petrel
import Testing
@testable import Catbird

@Suite("ChatTabSessionController")
@MainActor
struct ChatTabSessionControllerTests {
  private func makeAppState(userDID: String) async -> AppState {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    return AppState(userDID: userDID, client: client)
  }

  private func makeProfile(
    did: String,
    handle: String,
    displayName: String? = nil,
    chatDisabled: Bool? = nil
  ) throws -> ChatBskyActorDefs.ProfileViewBasic {
    try ChatBskyActorDefs.ProfileViewBasic(
      did: DID(didString: did),
      handle: Handle(handleString: handle),
      displayName: displayName,
      avatar: nil,
      associated: nil,
      viewer: nil,
      labels: nil,
      createdAt: nil,
      chatDisabled: chatDisabled,
      verification: nil,
      kind: nil
    )
  }

  private func makeBlueskyConvo(
    id: String,
    meDID: String = "did:plc:alice",
    peerDID: String = "did:plc:bob",
    peerHandle: String = "bob.test",
    peerName: String = "Bob"
  ) throws -> ChatBskyConvoDefs.ConvoView {
    let me = try makeProfile(did: meDID, handle: "alice.test", displayName: "Alice")
    let peer = try makeProfile(did: peerDID, handle: peerHandle, displayName: peerName)
    return ChatBskyConvoDefs.ConvoView(
      id: id,
      rev: "rev-\(id)",
      members: [me, peer],
      lastMessage: nil,
      lastReaction: nil,
      muted: false,
      status: .accepted,
      unreadCount: 0,
      kind: nil
    )
  }

  @Test("Account switch resets selection, search text, and unified conversations")
  func accountSwitchResetsSelectionSearchAndList() async throws {
    let session = ChatTabSessionController()
    let accountA = await makeAppState(userDID: "did:plc:accounta111111111111")
    let accountB = await makeAppState(userDID: "did:plc:accountb222222222222")
    let convo = try makeBlueskyConvo(id: "convo-1", meDID: accountA.userDID)

    session.syncAcceptedConversations([convo], appState: accountA)
    session.selectedConvoId = "convo-1"
    session.searchText = "bob"
    #expect(session.coordinator.blueskyConversations.count == 1)

    var didInvokeResetHook = false
    let didReset = session.resetUnifiedListForCurrentAccountIfNeeded(appState: accountB) {
      didInvokeResetHook = true
    }

    #expect(didReset)
    #expect(didInvokeResetHook)
    #expect(session.selectedConvoId == nil)
    #expect(session.searchText.isEmpty)
    #expect(session.coordinator.blueskyConversations.isEmpty)
  }

  @Test("Contact chatDisabled gating blocks routing and reports disabled state")
  func contactChatDisabledBlocksRouting() async throws {
    let session = ChatTabSessionController()
    let appState = await makeAppState(userDID: "did:plc:alice11111111111111")
    let disabledPeer = try makeProfile(
      did: "did:plc:disabledpeer111111",
      handle: "locked.test",
      displayName: "Locked",
      chatDisabled: true
    )
    let enabledPeer = try makeProfile(
      did: "did:plc:enabledpeer1111111",
      handle: "open.test",
      displayName: "Open",
      chatDisabled: false
    )

    #expect(session.isContactChatDisabled(disabledPeer))
    #expect(!session.isContactChatDisabled(enabledPeer))

    session.searchText = "locked"
    let outcome = await session.resolveContactRoute(for: disabledPeer, appState: appState)
    #expect(outcome == .blockedDisabled)
    #expect(session.searchText == "locked")
  }

  @Test("Search filtering narrows unified conversations by peer handle or display name")
  func filteredUnifiedConversationsMatchesSearchText() async throws {
    let session = ChatTabSessionController()
    let appState = await makeAppState(userDID: "did:plc:alice")
    let bobConvo = try makeBlueskyConvo(
      id: "convo-bob",
      peerDID: "did:plc:bob",
      peerHandle: "bob.test",
      peerName: "Bob Builder"
    )
    let carolConvo = try makeBlueskyConvo(
      id: "convo-carol",
      peerDID: "did:plc:carol",
      peerHandle: "carol.test",
      peerName: "Carol Danvers"
    )
    session.syncAcceptedConversations([bobConvo, carolConvo], appState: appState)

    #expect(session.filteredUnifiedConversations(currentUserDID: appState.userDID).count == 2)

    session.searchText = "carol"
    let filtered = session.filteredUnifiedConversations(currentUserDID: appState.userDID)
    #expect(filtered.map(\.id) == ["convo-carol"])
  }

  @Test("Spaces notice dismissal persists per key in injected UserDefaults")
  func spacesNoticeDismissalPersistsPerKey() {
    let suiteName = "ChatTabSessionControllerTests.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suiteName) else {
      Issue.record("Failed to create isolated UserDefaults suite")
      return
    }
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let session = ChatTabSessionController(userDefaults: defaults)
    let keyA = "mls.spacesNoticeDismissed.did:plc:a.missingScopes"
    let keyB = "mls.spacesNoticeDismissed.did:plc:b.missingScopes"

    #expect(!session.isSpacesNoticeDismissed(forKey: keyA))
    session.dismissSpacesNotice(forKey: keyA)
    #expect(session.isSpacesNoticeDismissed(forKey: keyA))
    #expect(!session.isSpacesNoticeDismissed(forKey: keyB))

    let restoredSession = ChatTabSessionController(userDefaults: defaults)
    #expect(restoredSession.isSpacesNoticeDismissed(forKey: keyA))
    #expect(!restoredSession.isSpacesNoticeDismissed(forKey: keyB))
  }

  @Test("Error state changes present and dismiss alerts cleanly")
  func errorStateAndAlertLifecycle() async {
    let session = ChatTabSessionController()
    let appState = await makeAppState(userDID: "did:plc:alice")
    let error = ChatManager.ChatError.networkError(code: 503)

    appState.chatManager.errorState = error
    session.handleErrorStateChange(oldError: nil, newError: error)

    #expect(session.isShowingErrorAlert)
    #expect(session.lastErrorMessage == error.localizedDescription)

    session.dismissErrorAlert(appState: appState)

    #expect(!session.isShowingErrorAlert)
    #expect(session.lastErrorMessage == nil)
    #expect(appState.chatManager.errorState == nil)
  }

  @Test("An empty inbox that can’t load says so on the page only")
  func failedLoadOfAnEmptyInboxDoesNotAlert() async throws {
    try await withUnreachableChat { appState in
      let session = ChatTabSessionController()

      await session.refreshAllConversations(appState: appState)

      guard case .fullFailure = session.coordinator.inboxLoadStatus else {
        Issue.record("The page shows \(session.coordinator.inboxLoadStatus)")
        return
      }
      #expect(appState.chatManager.errorState == nil)
    }
  }

  @Test("A list that stays on screen needs an alert to say that refreshing it failed")
  func failedRefreshOfAListAlerts() async throws {
    try await withUnreachableChat { appState in
      let session = ChatTabSessionController()
      session.coordinator.blueskyConversations = [try makeBlueskyConvo(id: "convo-1", meDID: appState.userDID)]

      await session.refreshAllConversations(appState: appState)

      #expect(appState.chatManager.errorState != nil)
    }
  }

  @Test("While encrypted chats are still loading, an alert says that the other chats failed to load")
  func failedLoadAlertsWhileEncryptedChatsLoad() async throws {
    try await withUnreachableChat { appState in
      let session = ChatTabSessionController()
      session.coordinator.mlsEnabled = true

      await session.refreshAllConversations(appState: appState)

      #expect(appState.chatManager.errorState != nil)
    }
  }

  @Test("A search covers the page’s own message, so a failed load alerts")
  func failedLoadDuringASearchAlerts() async throws {
    try await withUnreachableChat { appState in
      let session = ChatTabSessionController()
      session.searchText = "wren"

      await session.refreshAllConversations(appState: appState)

      #expect(appState.chatManager.errorState != nil)
    }
  }

  /// An account whose server answers every request with "not found".
  private func withUnreachableChat(_ check: (AppState) async throws -> Void) async throws {
    let server = ProfileSectionStubProtocol.makeServer()
    defer { ProfileSectionStubProtocol.release(server) }
    let client = try await ModerationStateNetworkHook.withProtocol(ProfileSectionStubProtocol.self) {
      await ATProtoClient(baseURL: server.baseURL)
    }
    let appState = AppState(userDID: "did:plc:alice", client: client)
    defer { appState.cleanup() }
    try await check(appState)
  }

  @Test("MLS left and deleted notifications clear matching selection and guard account DID")
  func mlsLeftAndDeletedNotificationsClearSelection() async {
    let session = ChatTabSessionController()
    let appState = await makeAppState(userDID: "did:plc:alice")
    let convoID = "11111111-1111-4111-8111-111111111111"

    session.selectedConvoId = convoID
    let otherAccountNote = Notification(
      name: Notification.Name("MLSConversationDeleted"),
      object: convoID,
      userInfo: ["userDID": "did:plc:someoneelse"]
    )
    session.handleMLSConversationDeletedNotification(otherAccountNote, appState: appState)
    #expect(session.selectedConvoId == convoID)

    let sameAccountNote = Notification(
      name: Notification.Name("MLSConversationDeleted"),
      object: convoID,
      userInfo: ["userDID": appState.userDID]
    )
    session.handleMLSConversationDeletedNotification(sameAccountNote, appState: appState)
    #expect(session.selectedConvoId == nil)

    session.selectedConvoId = convoID
    let leftNote = Notification(name: Notification.Name("MLSConversationLeft"), object: convoID)
    session.handleMLSConversationLeftNotification(leftNote)
    #expect(session.selectedConvoId == nil)
  }

  @Test("shownConversation returns nil when tab hidden, pushed, or MLS")
  func shownConversationRules() {
    let bskyShown = ChatTabSessionController.shownConversation(
      selection: "bsky-1",
      isTabVisible: true,
      hasPushedDestination: false,
      isMLS: { _ in false }
    )
    #expect(bskyShown == "bsky-1")

    let hidden = ChatTabSessionController.shownConversation(
      selection: "bsky-1",
      isTabVisible: false,
      hasPushedDestination: false,
      isMLS: { _ in false }
    )
    #expect(hidden == nil)

    let pushed = ChatTabSessionController.shownConversation(
      selection: "bsky-1",
      isTabVisible: true,
      hasPushedDestination: true,
      isMLS: { _ in false }
    )
    #expect(pushed == nil)

    let mls = ChatTabSessionController.shownConversation(
      selection: "11111111-1111-4111-8111-111111111111",
      isTabVisible: true,
      hasPushedDestination: false,
      isMLS: { _ in true }
    )
    #expect(mls == nil)
  }

  @Test("ChatInboxPrompt exposes canonical copy for Bluesky leave, owned group lock-and-leave, MLS delete/leave, and status")
  func chatInboxPromptCanonicalCopy() throws {
    let blueskyConvo = try makeBlueskyConvo(id: "convo-prompt")
    let directLeave = ChatInboxPrompt.leaveBluesky(blueskyConvo, isOwnedGroup: false)
    #expect(directLeave.title == "Leave Conversation?")
    #expect(directLeave.confirmButtonTitle == "Leave")
    #expect(directLeave.cancelButtonTitle == "Cancel")
    #expect(directLeave.message.contains("removed from your list"))

    let ownerLeave = ChatInboxPrompt.leaveBluesky(blueskyConvo, isOwnedGroup: true)
    #expect(ownerLeave.title == "Lock & Leave Group?")
    #expect(ownerLeave.confirmButtonTitle == "Lock & Leave")
    #expect(ownerLeave.message.contains("lock this group before leaving"))

    let ts = Date(timeIntervalSince1970: 1_730_000_000)
    let mlsConvo = MLSConversationModel(
      conversationID: "11111111-1111-4111-8111-111111111111",
      currentUserDID: "did:plc:alice",
      groupID: Data([1, 2, 3, 4]),
      epoch: 1,
      generation: 0,
      createdAt: ts,
      updatedAt: ts,
      lastMessageAt: ts,
      unreadCount: 0
    )
    let mlsDelete = ChatInboxPrompt.deleteMLSForMe(mlsConvo, targetDID: "did:plc:alice")
    #expect(mlsDelete.title == "Delete Conversation for Me?")
    #expect(mlsDelete.confirmButtonTitle == "Delete for Me")
    #expect(mlsDelete.message.contains("this device only"))

    let mlsLeave = ChatInboxPrompt.leaveMLS(mlsConvo)
    #expect(mlsLeave.title == "Leave Encrypted Conversation?")
    #expect(mlsLeave.confirmButtonTitle == "Leave")
    #expect(mlsLeave.message.contains("stop receiving new encrypted messages"))

    let status = ChatInboxPrompt.status(title: "Encrypted Chat", message: "Setup failed")
    #expect(status.title == "Encrypted Chat")
    #expect(status.message == "Setup failed")
    #expect(status.cancelButtonTitle == "OK")
  }
}
