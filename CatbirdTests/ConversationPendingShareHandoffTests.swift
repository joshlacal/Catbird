import CatbirdMLSCore
import Foundation
import Petrel
import Testing
@testable import Catbird

@Suite("ConversationPendingShareHandoff")
@MainActor
struct ConversationPendingShareHandoffTests {
  private let mlsConvoID = "11111111-1111-4111-8111-111111111111"

  // MARK: - Bluesky Pending Share Handoff

  @Test("Bluesky controller isolates scenes and applies pending share while preserving draft text")
  func blueskyPendingShareAppliesAndIsolatesScene() async throws {
    let appState = await makeAppState(userDID: "did:plc:alice")
    let sceneA = SceneNavigationContext(appState: appState, sceneID: UUID())
    let sceneB = SceneNavigationContext(appState: appState, sceneID: UUID())
    let store = PendingChatShareStore()

    let controller = BlueskyConversationDetailController(convoId: "convo-share")
    controller.ensureDataSource(appState: appState)
    controller.dataSource?.draftText = "Keep my typed text"

    let firstShare = try stageShare(in: store, scene: sceneA, convoId: "convo-share", rkey: "3kfirst")

    let consumedByOther = controller.consumePendingShareIfNeeded(
      sceneContext: sceneB, currentUserDID: appState.userDID, store: store
    )
    #expect(!consumedByOther)
    #expect(controller.stagedPostEmbed == nil)
    let stillPending = store.peek(
      sceneID: sceneA.sceneID, accountDID: appState.userDID, convoId: "convo-share"
    )
    #expect(stillPending?.id == firstShare.id)

    let prompted = controller.consumePendingShareIfNeeded(
      sceneContext: sceneA, currentUserDID: appState.userDID, store: store
    )
    #expect(!prompted)
    #expect(controller.dataSource?.draftText == "Keep my typed text")
    #expect(controller.dataSource?.draft.value.postRef == firstShare.postRef)
    #expect(store.peek(sceneID: sceneA.sceneID, accountDID: appState.userDID, convoId: "convo-share") == nil)
  }

  @Test("Bluesky controller prompts on replacement and handles keep vs confirm")
  func blueskyPendingShareReplacementPromptKeepAndConfirm() async throws {
    let appState = await makeAppState(userDID: "did:plc:alice")
    let scene = SceneNavigationContext(appState: appState, sceneID: UUID())
    let store = PendingChatShareStore()

    let controller = BlueskyConversationDetailController(convoId: "convo-share")
    controller.ensureDataSource(appState: appState)
    controller.dataSource?.draftText = "Keep my typed text"

    let firstShare = try stageShare(in: store, scene: scene, convoId: "convo-share", rkey: "3kfirst")
    let promptedFirst = controller.consumePendingShareIfNeeded(
      sceneContext: scene, currentUserDID: appState.userDID, store: store
    )
    #expect(!promptedFirst)

    let secondShare = try stageShare(in: store, scene: scene, convoId: "convo-share", rkey: "3ksecond")
    let promptedSecond = controller.consumePendingShareIfNeeded(
      sceneContext: scene, currentUserDID: appState.userDID, store: store
    )
    #expect(promptedSecond)
    #expect(controller.showingShareReplacementAlert)
    #expect(controller.shareAwaitingReplacement?.id == secondShare.id)

    controller.keepCurrentSharedPost(sceneContext: scene, currentUserDID: appState.userDID, store: store)
    #expect(!controller.showingShareReplacementAlert)
    #expect(controller.shareAwaitingReplacement == nil)
    #expect(controller.dataSource?.draft.value.postRef == firstShare.postRef)
    #expect(store.peek(sceneID: scene.sceneID, accountDID: appState.userDID, convoId: "convo-share") == nil)

    let thirdShare = try stageShare(in: store, scene: scene, convoId: "convo-share", rkey: "3kthird")
    let promptedThird = controller.consumePendingShareIfNeeded(
      sceneContext: scene, currentUserDID: appState.userDID, store: store
    )
    #expect(promptedThird)
    controller.confirmReplaceSharedPost(sceneContext: scene, currentUserDID: appState.userDID, store: store)
    #expect(!controller.showingShareReplacementAlert)
    #expect(controller.dataSource?.draft.value.postRef == thirdShare.postRef)
    #expect(controller.dataSource?.draftText == "Keep my typed text")
  }

  // MARK: - MLS Pending Share Handoff

  @Test("MLS controller isolates scenes and applies pending share while preserving draft text")
  func mlsPendingShareAppliesAndIsolatesScene() async throws {
    let appState = await makeAppState(userDID: "did:plc:alice")
    let sceneA = SceneNavigationContext(appState: appState, sceneID: UUID())
    let sceneB = SceneNavigationContext(appState: appState, sceneID: UUID())
    let store = PendingChatShareStore()

    let controller = MLSConversationDetailController(conversationId: mlsConvoID, operations: makeNoopMLSOperations())
    let dataSource = makeMLSDataSource(userDID: appState.userDID)
    dataSource.draftText = "Encrypted thoughts"
    controller.dataSource = dataSource

    let firstShare = try stageShare(in: store, scene: sceneA, convoId: mlsConvoID, rkey: "3kmls1")

    let consumedByOther = controller.consumePendingShareIfNeeded(
      sceneContext: sceneB, currentUserDID: appState.userDID, store: store
    )
    #expect(!consumedByOther)
    #expect(dataSource.attachedEmbed == nil)

    var appliedCount = 0
    let prompted = controller.consumePendingShareIfNeeded(
      sceneContext: sceneA, currentUserDID: appState.userDID, store: store,
      onApplied: { appliedCount += 1 }
    )
    #expect(!prompted)
    #expect(appliedCount == 1)
    #expect(dataSource.draftText == "Encrypted thoughts")
    if case .post(let embed) = dataSource.attachedEmbed {
      #expect(embed.uri == firstShare.postRef.uri.uriString())
    } else {
      Issue.record("Expected staged MLS post embed")
    }
  }

  @Test("Stale MLS data sources cannot consume a new account's share before or after a replacement prompt")
  func staleMLSDataSourceDefersPendingShare() async throws {
    let appState = await makeAppState(userDID: "did:plc:alice")
    let scene = SceneNavigationContext(appState: appState, sceneID: UUID())
    let store = PendingChatShareStore()
    let controller = MLSConversationDetailController(conversationId: mlsConvoID, operations: makeNoopMLSOperations())
    let stale = makeMLSDataSource(userDID: "did:plc:bob")
    controller.dataSource = stale
    let pending = try stageShare(in: store, scene: scene, convoId: mlsConvoID, rkey: "3kstage")
    controller.consumePendingShareIfNeeded(sceneContext: scene, currentUserDID: appState.userDID, store: store)
    #expect(stale.attachedEmbed == nil)
    #expect(store.peek(sceneID: scene.sceneID, accountDID: appState.userDID, convoId: mlsConvoID)?.id == pending.id)

    controller.dataSource = makeMLSDataSource(userDID: appState.userDID)
    controller.consumePendingShareIfNeeded(sceneContext: scene, currentUserDID: appState.userDID, store: store)
    let updated = try stageShare(in: store, scene: scene, convoId: mlsConvoID, rkey: "3kother")
    controller.consumePendingShareIfNeeded(sceneContext: scene, currentUserDID: appState.userDID, store: store)
    #expect(controller.showingShareReplacementAlert)
    controller.dataSource = stale
    controller.confirmReplaceSharedPost(sceneContext: scene, currentUserDID: appState.userDID, store: store)
    #expect(stale.attachedEmbed == nil)
    #expect(store.peek(sceneID: scene.sceneID, accountDID: appState.userDID, convoId: mlsConvoID)?.id == updated.id)
  }

  @Test("MLS controller prompts on replacement and swaps embed when confirmed")
  func mlsPendingShareReplacementPromptAndConfirm() async throws {
    let appState = await makeAppState(userDID: "did:plc:alice")
    let scene = SceneNavigationContext(appState: appState, sceneID: UUID())
    let store = PendingChatShareStore()

    let controller = MLSConversationDetailController(conversationId: mlsConvoID, operations: makeNoopMLSOperations())
    let dataSource = makeMLSDataSource(userDID: appState.userDID)
    dataSource.draftText = "Encrypted thoughts"
    controller.dataSource = dataSource

    _ = try stageShare(in: store, scene: scene, convoId: mlsConvoID, rkey: "3kmls1")
    let promptedFirst = controller.consumePendingShareIfNeeded(
      sceneContext: scene, currentUserDID: appState.userDID, store: store
    )
    #expect(!promptedFirst)

    let secondShare = try stageShare(in: store, scene: scene, convoId: mlsConvoID, rkey: "3kmls2")
    let promptedSecond = controller.consumePendingShareIfNeeded(
      sceneContext: scene, currentUserDID: appState.userDID, store: store
    )
    #expect(promptedSecond)
    #expect(controller.showingShareReplacementAlert)

    var appliedCount = 0
    controller.confirmReplaceSharedPost(
      sceneContext: scene, currentUserDID: appState.userDID, store: store,
      onApplied: { appliedCount += 1 }
    )
    #expect(appliedCount == 1)
    #expect(!controller.showingShareReplacementAlert)
    #expect(dataSource.draftText == "Encrypted thoughts")
    if case .post(let embed) = dataSource.attachedEmbed {
      #expect(embed.uri == secondShare.postRef.uri.uriString())
    } else {
      Issue.record("Expected replaced MLS post embed")
    }
  }
}

extension ConversationPendingShareHandoffTests {
  private func makeAppState(userDID: String = "did:plc:alice") async -> AppState {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    return AppState(userDID: userDID, client: client)
  }

  private func makeNoopMLSOperations() -> MLSConversationDetailOperations {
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

  private func makeMLSDataSource(userDID: String) -> MLSConversationDataSource {
    MLSConversationDataSource(
      conversationId: mlsConvoID,
      currentUserDID: userDID,
      appState: nil,
      actionPerformer: MLSMessageActionPerformer(
        edit: { _, _, _ in },
        unsend: { _, _ in },
        deleteForMe: { _, _ in }
      )
    )
  }

  private func stageShare(
    in store: PendingChatShareStore,
    scene: SceneNavigationContext,
    convoId: String,
    rkey: String
  ) throws -> PendingChatShare {
    let post = PublicPostTestFixtures.makePostView(
      uri: try ATProtocolURI(uriString: "at://did:plc:author/app.bsky.feed.post/\(rkey)"),
      authorDID: try DID(didString: "did:plc:author"),
      text: "Post \(rkey)"
    )
    let share = PendingChatShare(
      originSceneID: scene.sceneID,
      accountDID: "did:plc:alice",
      convoId: convoId,
      postRef: ComAtprotoRepoStrongRef(uri: post.uri, cid: post.cid),
      previewEmbed: PendingChatShare.makePreviewEmbed(from: post),
      mlsPostEmbed: PendingChatShare.makeMLSPostEmbed(from: post)
    )
    store.stage(share)
    return share
  }
}

@Suite("BlueskyConversationBudgetGuard")
@MainActor
struct BlueskyConversationBudgetGuardTests {
  @Test("BlueskyConversationDataSource blocks over-limit submitDraft and sendMessage without clearing draft")
  func blueskyOverLimitGuardPreservesDraft() async {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let appState = AppState(userDID: "did:plc:alice", client: client)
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
}
