import CatbirdMLSCore
import Foundation
import Petrel
import Testing
@testable import Catbird

@Suite("MacOSChatParity")
@MainActor
struct MacOSChatParityTests {
  private let convoID = "11111111-1111-4111-8111-111111111111"

  private func makeAppState(userDID: String = "did:plc:alice") async -> AppState {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    return AppState(userDID: userDID, client: client)
  }

  private func makeNoopOperations() -> MLSConversationDetailOperations {
    MLSConversationDetailOperations(
      hasCoordinator: { _ in false },
      historyBackupEnabled: { _, _ in true },
      setHistoryBackupEnabled: { _, _, _ in },
      pendingGroupCreationStatus: { _, _ in nil },
      retryPendingGroupCreation: { _, _ in },
      cancelPendingGroupCreation: { _, _ in },
      reenrollUnregisteredDevice: { _ in },
      getGroupMetadata: { _, _ in MLSGroupMetadataSnapshot(title: nil, description: nil) },
      updateGroupMetadata: { _, _, title, desc in
        MLSGroupMetadataSnapshot(title: title, description: desc)
      },
      listConversations: { _ in [] },
      listMembers: { _, _ in [] },
      listInviteLinks: { _, _ in [] },
      listJoinRequests: { _, _ in [] },
      leaveConversation: { appState, _ in appState.userDID },
      removeGroupMember: { _, _, _ in },
      reloadMLSConversations: { _ in },
      purgeImageCache: { _ in }
    )
  }

  private func makeProfile(
    did: String,
    handle: String,
    displayName: String? = nil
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
      chatDisabled: nil,
      verification: nil,
      kind: nil
    )
  }

  private func makeBlueskyMessage(
    id: String,
    senderDID: String,
    text: String
  ) throws -> ChatBskyConvoDefs.MessageView {
    ChatBskyConvoDefs.MessageView(
      id: id,
      rev: "1",
      text: text,
      facets: nil,
      embed: nil,
      reactions: nil,
      replyTo: nil,
      sender: ChatBskyConvoDefs.MessageViewSender(did: try DID(didString: senderDID)),
      sentAt: ATProtocolDate(date: Date(timeIntervalSince1970: 1_700_000_000))
    )
  }

  private func makeMLSMessage(
    id: String,
    senderDID: String,
    currentUserDID: String = "did:plc:alice",
    text: String = "Hello encrypted world"
  ) -> MLSMessageAdapter {
    MLSMessageAdapter(
      id: id,
      text: text,
      senderDID: senderDID,
      currentUserDID: currentUserDID,
      sentAt: Date(timeIntervalSince1970: 1_700_000_000),
      isSystemMessage: false,
      sendState: .sent
    )
  }

  // MARK: - BlueskyController Reply & Report Wiring

  @Test("Bluesky controller wires reply target, banner text, and gating for deleted accounts")
  func blueskyReplyAndGating() async throws {
    let appState = await makeAppState(userDID: "did:plc:alice")
    let alice = try makeProfile(did: "did:plc:alice", handle: "alice.test", displayName: "Alice")
    let bob = try makeProfile(did: "did:plc:bob", handle: "bob.test", displayName: "Bob")
    let deleted = try makeProfile(did: "did:plc:gone", handle: "missing.invalid")

    appState.chatManager.conversations = [
      ChatBskyConvoDefs.ConvoView(
        id: "convo-active",
        rev: "1",
        members: [alice, bob],
        lastMessage: nil,
        lastReaction: nil,
        muted: false,
        status: .accepted,
        unreadCount: 0,
        kind: nil
      ),
      ChatBskyConvoDefs.ConvoView(
        id: "convo-deleted",
        rev: "1",
        members: [alice, deleted],
        lastMessage: nil,
        lastReaction: nil,
        muted: false,
        status: .accepted,
        unreadCount: 0,
        kind: nil
      )
    ]

    let msgView = try makeBlueskyMessage(id: "msg-1", senderDID: "did:plc:bob", text: "Ping")
    let adapter = BlueskyMessageAdapter(
      messageView: msgView,
      currentUserDID: "did:plc:alice",
      senderProfile: bob
    )

    let activeController = BlueskyConversationDetailController(convoId: "convo-active")
    activeController.ensureDataSource(appState: appState)
    activeController.beginReply(to: adapter, in: appState.chatManager, currentUserDID: appState.userDID)

    #expect(activeController.replyBannerText == "Ping")
    #expect(activeController.replyBannerTitle?.contains("Bob") == true)

    activeController.cancelReply()
    #expect(activeController.replyBannerText == nil)
    #expect(activeController.replyBannerTitle == nil)

    let deletedController = BlueskyConversationDetailController(convoId: "convo-deleted")
    deletedController.ensureDataSource(appState: appState)
    deletedController.beginReply(to: adapter, in: appState.chatManager, currentUserDID: appState.userDID)
    #expect(deletedController.replyBannerText == nil)
  }

  @Test("Bluesky controller tracks report sheet state and resolves original message")
  func blueskyReportLifecycle() async throws {
    let appState = await makeAppState(userDID: "did:plc:alice")
    let msgView = try makeBlueskyMessage(id: "msg-report", senderDID: "did:plc:bob", text: "Spam")
    appState.chatManager.setOriginalMessagesForTesting(["msg-report": msgView], for: "convo-report")

    let controller = BlueskyConversationDetailController(convoId: "convo-report")
    controller.requestReportMessage(id: "msg-report")

    #expect(controller.showingReportSheet)
    #expect(controller.messageToReport == "msg-report")
    #expect(controller.originalMessageToReport(in: appState.chatManager)?.id == "msg-report")

    controller.dismissReportMessage()
    #expect(!controller.showingReportSheet)
    #expect(controller.messageToReport == nil)
    #expect(controller.originalMessageToReport(in: appState.chatManager) == nil)
  }

  // MARK: - MLS imageSender Account-Switch & Lifecycle Reset

  @Test("MLS controller scopes imageSender to active account and resets on disappear or initialize")
  func mlsImageSenderResetAcrossAccountSwitchAndLifecycle() async {
    let aliceState = await makeAppState(userDID: "did:plc:alice")
    let bobState = await makeAppState(userDID: "did:plc:bob")
    let controller = MLSConversationDetailController(
      conversationId: convoID,
      operations: makeNoopOperations()
    )

    let aliceSender1 = controller.resolvedImageSender(for: aliceState)
    let aliceSender2 = controller.resolvedImageSender(for: aliceState)
    #expect(aliceSender1 === aliceSender2)
    #expect(controller.imageSenderAccountDID == "did:plc:alice")

    // Switching accounts must produce a fresh MLSImageSender bound to the new account.
    let bobSender = controller.resolvedImageSender(for: bobState)
    #expect(bobSender !== aliceSender1)
    #expect(controller.imageSenderAccountDID == "did:plc:bob")

    // Disappearing clears the cached imageSender.
    controller.handleOnDisappear()
    #expect(controller.imageSender == nil)
    #expect(controller.imageSenderAccountDID == nil)

    // Re-initializing a conversation also clears any prior imageSender.
    _ = controller.resolvedImageSender(for: aliceState)
    #expect(controller.imageSender != nil)
    await controller.initializeConversation(appState: bobState)
    #expect(controller.imageSender == nil)
    #expect(controller.imageSenderAccountDID == nil)
  }

  // MARK: - MLS Edit, Delete, Report & Off-MainActor Image Read

  @Test("MLS controller wires edit session, delete-for-me, and message reporting")
  func mlsEditDeleteAndReportWiring() async {
    let controller = MLSConversationDetailController(
      conversationId: convoID,
      operations: makeNoopOperations()
    )
    let dataSource = MLSConversationDataSource(
      conversationId: convoID,
      currentUserDID: "did:plc:alice",
      appState: nil,
      actionPerformer: MLSMessageActionPerformer(
        edit: { _, _, _ in }, unsend: { _, _ in }, deleteForMe: { _, _ in }
      )
    )
    dataSource.setActionConsentForTesting(resolved: true, pending: false)
    controller.dataSource = dataSource

    let ownMessage = makeMLSMessage(id: "own-1", senderDID: "did:plc:alice", text: "Original")
    controller.beginEditing(ownMessage)
    #expect(controller.editSession.message?.id == "own-1")
    #expect(dataSource.draftText == "Original")

    controller.cancelEditing()
    #expect(controller.editSession.message == nil)
    #expect(dataSource.draftText.isEmpty)

    let peerMessage = makeMLSMessage(id: "peer-1", senderDID: "did:plc:bob#device-1", text: "Hey")
    controller.requestDeleteForMe(peerMessage)
    #expect(controller.deleteForMeMessageID == "peer-1")
    controller.cancelDeleteForMe()
    #expect(controller.deleteForMeMessageID == nil)

    // Self-reports are ignored.
    controller.requestReportMessage(ownMessage, currentUserDID: "did:plc:alice")
    #expect(controller.reportTarget == nil)

    // Peer message reports resolve root DID and preserve messageId.
    controller.requestReportMessage(peerMessage, currentUserDID: "did:plc:alice")
    #expect(controller.reportTarget?.did == "did:plc:bob")
    #expect(controller.reportTarget?.messageId == "peer-1")
  }

  @Test("readImageFileData loads valid file off MainActor and rejects oversized files")
  func readImageFileDataValidatesSize() async throws {
    let tempDir = FileManager.default.temporaryDirectory
    let smallURL = tempDir.appendingPathComponent("catbird-small-\(UUID().uuidString).bin")
    let largeURL = tempDir.appendingPathComponent("catbird-large-\(UUID().uuidString).bin")
    defer {
      try? FileManager.default.removeItem(at: smallURL)
      try? FileManager.default.removeItem(at: largeURL)
    }

    let expectedBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A])
    try expectedBytes.write(to: smallURL)
    let loaded = try await MLSConversationDetailController.readImageFileData(
      from: smallURL,
      maxBytes: 1024
    )
    #expect(loaded == expectedBytes)

    let oversizedBytes = Data(repeating: 0xAB, count: 2048)
    try oversizedBytes.write(to: largeURL)
    do {
      _ = try await MLSConversationDetailController.readImageFileData(
        from: largeURL,
        maxBytes: 1024
      )
      Issue.record("Expected fileTooLarge error for oversized file")
    } catch let error as MLSConversationDetailController.ImageFileLoadError {
      #expect(error == .fileTooLarge(maxBytes: 1024))
    }
  }

  // MARK: - Grapheme Budget Guard

  @Test("BlueskyConversationDataSource blocks over-limit submitDraft and sendMessage without clearing draft")
  func blueskyOverLimitGuardPreservesDraft() async {
    let appState = await makeAppState(userDID: "did:plc:alice")
    var sendCallCount = 0
    let dataSource = BlueskyConversationDataSource(
      chatManager: appState.chatManager,
      convoID: "convo-limit",
      currentUserDID: appState.userDID,
      appState: nil,
      messageSender: { _, _, _, _, _ in
        sendCallCount += 1
        return true
      }
    )

    let overLimitText = String(repeating: "a", count: ChatManager.maxMessageGraphemes + 1)
    dataSource.draftText = overLimitText
    dataSource.submitDraft()

    #expect(dataSource.draftText == overLimitText)
    #expect(dataSource.pendingSends.isEmpty)
    #expect(sendCallCount == 0)

    let sent = await dataSource.sendMessage(text: overLimitText, embed: nil, replyTo: nil)
    #expect(!sent)
    #expect(dataSource.pendingSends.isEmpty)
    #expect(sendCallCount == 0)

    // Surrounding whitespace that trims to the exact limit is still allowed.
    let exactLimitWithPadding = "  \(String(repeating: "b", count: ChatManager.maxMessageGraphemes))  "
    let allowed = await dataSource.sendMessage(text: exactLimitWithPadding, embed: nil, replyTo: nil)
    #expect(allowed)
    #expect(sendCallCount == 1)
  }

  // MARK: - Shared Pending Share Handoff

  private func makePendingShare(
    sceneID: UUID,
    accountDID: String,
    convoId: String,
    rkey: String,
    text: String
  ) throws -> PendingChatShare {
    let post = PublicPostTestFixtures.makePostView(
      uri: try ATProtocolURI(uriString: "at://did:plc:author/app.bsky.feed.post/\(rkey)"),
      authorDID: try DID(didString: "did:plc:author"),
      text: text
    )
    return PendingChatShare(
      originSceneID: sceneID,
      accountDID: accountDID,
      convoId: convoId,
      postRef: ComAtprotoRepoStrongRef(uri: post.uri, cid: post.cid),
      previewEmbed: PendingChatShare.makePreviewEmbed(from: post),
      mlsPostEmbed: PendingChatShare.makeMLSPostEmbed(from: post)
    )
  }

  @Test("Bluesky controller consumes pending share, prompts on replacement, and enforces scene isolation")
  func blueskyControllerPendingShareHandoff() async throws {
    let appState = await makeAppState(userDID: "did:plc:alice")
    let sceneA = SceneNavigationContext(appState: appState, sceneID: UUID())
    let sceneB = SceneNavigationContext(appState: appState, sceneID: UUID())
    let store = PendingChatShareStore()

    let controller = BlueskyConversationDetailController(convoId: "convo-share")
    controller.ensureDataSource(appState: appState)
    controller.dataSource?.draftText = "Keep my typed text"

    let firstShare = try makePendingShare(
      sceneID: sceneA.sceneID,
      accountDID: appState.userDID,
      convoId: "convo-share",
      rkey: "3kfirst",
      text: "First post"
    )
    store.stage(firstShare)

    // Another window cannot consume sceneA's pending share.
    let consumedByOther = controller.consumePendingShareIfNeeded(
      sceneContext: sceneB,
      currentUserDID: appState.userDID,
      store: store
    )
    #expect(!consumedByOther)
    #expect(controller.stagedPostEmbed == nil)
    let stillPending = store.peek(
      sceneID: sceneA.sceneID,
      accountDID: appState.userDID,
      convoId: "convo-share"
    )
    #expect(stillPending?.id == firstShare.id)

    // Owning scene applies the share immediately and preserves typed text.
    let promptedFirst = controller.consumePendingShareIfNeeded(
      sceneContext: sceneA,
      currentUserDID: appState.userDID,
      store: store
    )
    #expect(!promptedFirst)
    #expect(controller.dataSource?.draftText == "Keep my typed text")
    #expect(controller.dataSource?.draft.value.postRef == firstShare.postRef)
    #expect(store.peek(sceneID: sceneA.sceneID, accountDID: appState.userDID, convoId: "convo-share") == nil)

    // Sharing a second distinct post prompts for replacement.
    let secondShare = try makePendingShare(
      sceneID: sceneA.sceneID,
      accountDID: appState.userDID,
      convoId: "convo-share",
      rkey: "3ksecond",
      text: "Second post"
    )
    store.stage(secondShare)
    let prompted = controller.consumePendingShareIfNeeded(
      sceneContext: sceneA,
      currentUserDID: appState.userDID,
      store: store
    )
    #expect(prompted)
    #expect(controller.showingShareReplacementAlert)
    #expect(controller.shareAwaitingReplacement?.id == secondShare.id)

    // Keeping current discards the pending share and retains the first post.
    controller.keepCurrentSharedPost(sceneContext: sceneA, currentUserDID: appState.userDID, store: store)
    #expect(!controller.showingShareReplacementAlert)
    #expect(controller.shareAwaitingReplacement == nil)
    #expect(controller.dataSource?.draft.value.postRef == firstShare.postRef)
    #expect(store.peek(sceneID: sceneA.sceneID, accountDID: appState.userDID, convoId: "convo-share") == nil)

    // Confirming replacement swaps the attached post while keeping typed text intact.
    let thirdShare = try makePendingShare(
      sceneID: sceneA.sceneID,
      accountDID: appState.userDID,
      convoId: "convo-share",
      rkey: "3kthird",
      text: "Third post"
    )
    store.stage(thirdShare)
    let promptedThird = controller.consumePendingShareIfNeeded(
      sceneContext: sceneA,
      currentUserDID: appState.userDID,
      store: store
    )
    #expect(promptedThird)
    controller.confirmReplaceSharedPost(sceneContext: sceneA, currentUserDID: appState.userDID, store: store)
    #expect(!controller.showingShareReplacementAlert)
    #expect(controller.dataSource?.draft.value.postRef == thirdShare.postRef)
    #expect(controller.dataSource?.draftText == "Keep my typed text")
  }

  @Test("MLSConversationDetailController consumes pending share, prompts on replacement, and enforces scene isolation")
  func mlsControllerPendingShareHandoff() async throws {
    let appState = await makeAppState(userDID: "did:plc:alice")
    let sceneA = SceneNavigationContext(appState: appState, sceneID: UUID())
    let sceneB = SceneNavigationContext(appState: appState, sceneID: UUID())
    let store = PendingChatShareStore()

    let controller = MLSConversationDetailController(
      conversationId: convoID,
      operations: makeNoopOperations()
    )
    let dataSource = MLSConversationDataSource(
      conversationId: convoID,
      currentUserDID: appState.userDID,
      appState: nil,
      actionPerformer: MLSMessageActionPerformer(
        edit: { _, _, _ in }, unsend: { _, _ in }, deleteForMe: { _, _ in }
      )
    )
    dataSource.draftText = "Encrypted thoughts"
    controller.dataSource = dataSource

    let firstShare = try makePendingShare(
      sceneID: sceneA.sceneID,
      accountDID: appState.userDID,
      convoId: convoID,
      rkey: "3kmls1",
      text: "First MLS post"
    )
    store.stage(firstShare)

    // Another window cannot consume sceneA's pending share.
    let consumedByOther = controller.consumePendingShareIfNeeded(
      sceneContext: sceneB,
      currentUserDID: appState.userDID,
      store: store
    )
    #expect(!consumedByOther)
    #expect(dataSource.attachedEmbed == nil)

    // Owning scene applies the share immediately and preserves typed text.
    var appliedCount = 0
    #expect(
      !controller.consumePendingShareIfNeeded(
        sceneContext: sceneA,
        currentUserDID: appState.userDID,
        store: store,
        onApplied: { appliedCount += 1 }
      )
    )
    #expect(appliedCount == 1)
    #expect(dataSource.draftText == "Encrypted thoughts")
    if case .post(let embed) = dataSource.attachedEmbed {
      #expect(embed.uri == firstShare.postRef.uri.uriString())
    } else {
      Issue.record("Expected staged MLS post embed")
    }

    // Sharing a second post while an attachment exists prompts for replacement.
    let secondShare = try makePendingShare(
      sceneID: sceneA.sceneID,
      accountDID: appState.userDID,
      convoId: convoID,
      rkey: "3kmls2",
      text: "Second MLS post"
    )
    store.stage(secondShare)
    let promptedSecond = controller.consumePendingShareIfNeeded(
      sceneContext: sceneA,
      currentUserDID: appState.userDID,
      store: store
    )
    #expect(promptedSecond)
    #expect(controller.showingShareReplacementAlert)

    // Confirming replacement swaps the embed and preserves typed text.
    controller.confirmReplaceSharedPost(
      sceneContext: sceneA,
      currentUserDID: appState.userDID,
      store: store,
      onApplied: { appliedCount += 1 }
    )
    #expect(appliedCount == 2)
    #expect(!controller.showingShareReplacementAlert)
    #expect(dataSource.draftText == "Encrypted thoughts")
    if case .post(let embed) = dataSource.attachedEmbed {
      #expect(embed.uri == secondShare.postRef.uri.uriString())
    } else {
      Issue.record("Expected replaced MLS post embed")
    }
  }

  // MARK: - MLS & Chat Notification Deep-Link Routing
}

@Suite("MacOSChatNotificationRouting")
@MainActor
struct MacOSChatNotificationRoutingTests {
  @Test("MLS notification deep-link routing validates canonical IDs and active account")
  func mlsNotificationDeepLinkRouting() {
    let canonicalID = "11111111-1111-4111-8111-111111111111"
    let resolvedID = "22222222-2222-4222-8222-222222222222"

    // Prefers resolved conversation ID when present.
    let resolvedRequest = NotificationManager.mlsNotificationRouteRequest(
      resolvedConversationID: resolvedID,
      fallbackConversationID: canonicalID,
      accountDID: "did:plc:alice",
      activeAccountDID: "did:plc:alice"
    )
    #expect(resolvedRequest?.accountDID == "did:plc:alice")
    #expect(
      resolvedRequest?.command
        == .navigate(.mlsConversation(resolvedID), tabIndex: AppNavigationManager.chatTabIndex)
    )

    // Falls back to canonical UUID when unresolved.
    let fallbackRequest = NotificationManager.mlsNotificationRouteRequest(
      resolvedConversationID: nil,
      fallbackConversationID: canonicalID,
      accountDID: "did:plc:alice",
      activeAccountDID: "did:plc:alice"
    )
    #expect(
      fallbackRequest?.command
        == .navigate(.mlsConversation(canonicalID), tabIndex: AppNavigationManager.chatTabIndex)
    )

    // Refuses non-canonical unresolved IDs.
    let invalidIDRequest = NotificationManager.mlsNotificationRouteRequest(
      resolvedConversationID: nil,
      fallbackConversationID: "not-a-canonical-id",
      accountDID: "did:plc:alice",
      activeAccountDID: "did:plc:alice"
    )
    #expect(invalidIDRequest == nil)

    // Refuses mismatched active account DID.
    let wrongAccountRequest = NotificationManager.mlsNotificationRouteRequest(
      resolvedConversationID: canonicalID,
      fallbackConversationID: canonicalID,
      accountDID: "did:plc:alice",
      activeAccountDID: "did:plc:bob"
    )
    #expect(wrongAccountRequest == nil)
  }

  @Test("Bluesky chat notification deep-link routing validates active account and conversation ID")
  func chatNotificationDeepLinkRouting() {
    let request = NotificationManager.chatNotificationRouteRequest(
      conversationID: "3kconvo123",
      accountDID: "did:plc:alice",
      activeAccountDID: "did:plc:alice"
    )
    #expect(request?.accountDID == "did:plc:alice")
    #expect(
      request?.command
        == .navigate(.conversation("3kconvo123"), tabIndex: AppNavigationManager.chatTabIndex)
    )

    let wrongAccount = NotificationManager.chatNotificationRouteRequest(
      conversationID: "3kconvo123",
      accountDID: "did:plc:alice",
      activeAccountDID: "did:plc:bob"
    )
    #expect(wrongAccount == nil)

    let emptyConvo = NotificationManager.chatNotificationRouteRequest(
      conversationID: "",
      accountDID: "did:plc:alice",
      activeAccountDID: "did:plc:alice"
    )
    #expect(emptyConvo == nil)
  }
}
