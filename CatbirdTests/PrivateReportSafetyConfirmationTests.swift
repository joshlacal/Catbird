import Foundation
import Petrel
import PetrelCatbird
import Testing
@testable import Catbird

@Suite("Private Report Safety Confirmation")
struct PrivateReportSafetyConfirmationTests {
  private func makeAuthor(did: String, handle: String, displayName: String? = nil) throws
    -> AppBskyActorDefs.ProfileViewBasic
  {
    AppBskyActorDefs.ProfileViewBasic(
      did: try DID(didString: did),
      handle: try Handle(handleString: handle),
      displayName: displayName,
      pronouns: nil,
      avatar: nil,
      associated: nil,
      viewer: nil,
      labels: nil,
      createdAt: nil,
      verification: nil,
      status: nil,
      debug: nil
    )
  }

  @Test("Non-owner Circle member gets mute author, block author, and mute circle actions")
  func circleMemberSafetyOptions() {
    let options = PrivateReportSafetyPolicy.circleOptions(
      currentUserDID: "did:plc:viewer",
      authorDID: "did:plc:harasser",
      circleOwnerDID: "did:plc:owner",
      isCircleMuted: false,
      isCircleEncrypted: true
    )

    #expect(options.canMuteAuthor)
    #expect(options.canBlockAuthor)
    #expect(options.canMuteCircle)
    #expect(!options.canRemoveMember)
    #expect(options.hasAnyAction)

    let footer = PrivateReportSafetyPolicy.circleFooter(for: options)
    #expect(footer != nil)
    #expect(footer?.contains("Muting hides their posts") == true)
    #expect(footer?.contains("Blocking prevents all interaction") == true)
    #expect(footer?.contains("declines pending encrypted chat requests") == true)
    #expect(footer?.contains("review and leave shared encrypted chats") == true)
    #expect(footer?.contains("and leaves shared encrypted chats") == false)
  }

  @Test("Encrypted Circle owner gets remove member action and key rotation footer")
  func encryptedCircleOwnerSafetyOptions() {
    let options = PrivateReportSafetyPolicy.circleOptions(
      currentUserDID: "did:plc:owner",
      authorDID: "did:plc:member",
      circleOwnerDID: "did:plc:owner",
      isCircleMuted: false,
      isCircleEncrypted: true
    )

    #expect(options.canMuteAuthor)
    #expect(options.canBlockAuthor)
    #expect(options.canMuteCircle)
    #expect(options.canRemoveMember)

    let footer = PrivateReportSafetyPolicy.circleFooter(for: options)
    #expect(footer?.contains("Blocking prevents all interaction") == true)
    #expect(footer?.contains("declines pending encrypted chat requests") == true)
    #expect(footer?.contains("review and leave shared encrypted chats") == true)
    #expect(footer?.contains("and leaves shared encrypted chats") == false)
    #expect(footer?.contains("rotates encryption keys") == true)
  }

  @Test("Standard Circle owner gets remove member action without key rotation claim")
  func standardCircleOwnerSafetyOptions() {
    let options = PrivateReportSafetyPolicy.circleOptions(
      currentUserDID: "did:plc:owner",
      authorDID: "did:plc:member",
      circleOwnerDID: "did:plc:owner",
      isCircleMuted: true,
      isCircleEncrypted: false
    )

    #expect(options.canMuteAuthor)
    #expect(options.canBlockAuthor)
    #expect(!options.canMuteCircle)
    #expect(options.canRemoveMember)

    let footer = PrivateReportSafetyPolicy.circleFooter(for: options)
    #expect(footer?.contains("Blocking prevents all interaction") == true)
    #expect(footer?.contains("declines pending encrypted chat requests") == true)
    #expect(footer?.contains("review and leave shared encrypted chats") == true)
    #expect(footer?.contains("and leaves shared encrypted chats") == false)
    #expect(footer?.contains("rotates encryption keys") == false)
    #expect(footer?.contains("revokes their access") == true)
  }

  @Test("Self-report in Circle prevents self-mute, self-block, and owner self-removal")
  func circleSelfReportGuard() {
    let ownerSelf = PrivateReportSafetyPolicy.circleOptions(
      currentUserDID: "did:plc:owner",
      authorDID: "did:plc:owner",
      circleOwnerDID: "did:plc:owner",
      isCircleMuted: false,
      isCircleEncrypted: true
    )

    #expect(!ownerSelf.canMuteAuthor)
    #expect(!ownerSelf.canBlockAuthor)
    #expect(!ownerSelf.canRemoveMember)
    #expect(ownerSelf.canMuteCircle)

    let ownerSelfFooter = PrivateReportSafetyPolicy.circleFooter(for: ownerSelf)
    #expect(ownerSelfFooter?.contains("Muting a Circle hides its posts and notifications") == true)
    #expect(ownerSelfFooter?.contains("Blocking") == false)

    let mutedSelf = PrivateReportSafetyPolicy.circleOptions(
      currentUserDID: "did:plc:member",
      authorDID: "did:plc:member",
      circleOwnerDID: "did:plc:owner",
      isCircleMuted: true,
      isCircleEncrypted: false
    )

    #expect(!mutedSelf.hasAnyAction)
    #expect(PrivateReportSafetyPolicy.circleFooter(for: mutedSelf) == nil)
  }

  @Test("MLS report options expose block sender and leave chat for other participants")
  func mlsReportSafetyOptions() {
    let options = PrivateReportSafetyPolicy.mlsOptions(
      currentUserDID: "did:plc:viewer",
      reportedDID: "did:plc:spammer",
      conversationID: "convo-123"
    )

    #expect(options.canBlockSender)
    #expect(options.canLeaveConversation)
    #expect(options.hasAnyAction)
    #expect(PrivateReportSafetyPolicy.mlsFooter(for: options) != nil)
  }

  @Test("MLS self-report hides block sender while keeping leave chat")
  func mlsSelfReportGuard() {
    let options = PrivateReportSafetyPolicy.mlsOptions(
      currentUserDID: "did:plc:viewer",
      reportedDID: "did:plc:viewer",
      conversationID: "convo-123"
    )

    #expect(!options.canBlockSender)
    #expect(options.canLeaveConversation)
    #expect(options.hasAnyAction)
  }

  @MainActor
  private func makePost(author: AppBskyActorDefs.ProfileViewBasic) throws -> AppBskyFeedDefs.PostView {
    let postURI = try ATProtocolURI(
      uriString: "at:space/did:plc:alice/blue.catbird.circle/3abc/did:plc:author1/app.bsky.feed.post/post1"
    )
    let postRecord = AppBskyFeedPost(
      text: "Private post content that must not be sent",
      entities: nil,
      facets: nil,
      reply: nil,
      embed: nil,
      langs: [],
      labels: nil,
      tags: nil,
      createdAt: ATProtocolDate(date: Date())
    )
    return AppBskyFeedDefs.PostView(
      uri: postURI,
      cid: CIDString(CID.fromDAGCBOR(Data("post-cid".utf8))),
      author: author,
      record: ATProtocolUnknown.record(postRecord),
      embed: nil,
      bookmarkCount: nil,
      replyCount: 0,
      repostCount: 0,
      likeCount: 0,
      quoteCount: 0,
      indexedAt: ATProtocolDate(date: Date()),
      viewer: nil,
      labels: nil,
      threadgate: nil,
      debug: nil
    )
  }

  @MainActor
  @Test("CircleReportView retains reported author from both PostView and CircleStory")
  func circleReportRetainsAuthorIdentity() throws {
    let author = try makeAuthor(did: "did:plc:author1", handle: "alex.bsky.social", displayName: "Alex")
    let postView = try makePost(author: author)
    let postReportView = CircleReportView(post: postView, circle: CircleTestFixtures.family)
    #expect(postReportView.author.did == author.did)
    #expect(postReportView.author.handle == author.handle)
    #expect(!postReportView.isStory)

    let storyURI = try ATProtocolURI(
      uriString: "at:space/did:plc:alice/blue.catbird.circle/3abc/did:plc:author1/blue.catbird.circle.story/story1"
    )
    let story = CircleStory(
      uri: storyURI,
      circle: CircleTestFixtures.family,
      author: author,
      createdAt: "2026-01-01T00:00:00Z",
      expiresAt: "2026-01-02T00:00:00Z",
      sealedJSON: "{}",
      endsAt: Date().addingTimeInterval(3600),
      cid: CIDString(CID.fromDAGCBOR(Data("story-cid".utf8)))
    )

    let storyReportView = CircleReportView(story: story)
    #expect(storyReportView.author.did == author.did)
    #expect(storyReportView.author.handle == author.handle)
    #expect(storyReportView.isStory)
  }

  @Test("Private moderation payloads remain metadata-only")
  func privateModerationMetadataOnly() throws {
    let spaceURI = CircleTestFixtures.family.uri.uriString()
    #expect(CatbirdModeration.circleReason(space: spaceURI) == "Catbird Circle report. Circle: \(spaceURI)")
    #expect(CatbirdModeration.chatReason == "Catbird encrypted chat report")

    let subject = try CatbirdModeration.chatSubject(
      senderDID: "did:plc:sender",
      conversationID: "convo-42",
      messageID: "msg-99"
    )
    if case .unexpected = subject {
      // Expected ChatBskyConvoDefs.MessageRef metadata-only subject
    } else {
      Issue.record("Expected metadata-only chat subject")
    }
  }

  private enum StubSafetyError: Error, Equatable {
    case failed
  }

  @MainActor
  @Test("On-demand MLS block opens coordinator and skips direct graph fallback")
  func onDemandMLSBlockUsesCoordinator() async throws {
    var mlsBlockedDIDs: [String] = []
    var checkedGraphBlock = false
    var graphBlockedDIDs: [String] = []

    let blocked = try await AppState.executeAccountBlock(
      did: "did:plc:harasser",
      tryMLSBlock: { did in
        mlsBlockedDIDs.append(did)
        return true
      },
      isBlocking: { _ in
        checkedGraphBlock = true
        return false
      },
      graphBlock: { did in
        graphBlockedDIDs.append(did)
        return true
      }
    )

    #expect(blocked)
    #expect(mlsBlockedDIDs == ["did:plc:harasser"])
    #expect(!checkedGraphBlock)
    #expect(graphBlockedDIDs.isEmpty)
  }

  @MainActor
  @Test("Block fallback publishes ATProto block once when MLS is unavailable")
  func blockFallbackPublishesWhenNotAlreadyBlocked() async throws {
    var graphBlockedDIDs: [String] = []

    let blocked = try await AppState.executeAccountBlock(
      did: "did:plc:harasser",
      tryMLSBlock: { _ in false },
      isBlocking: { _ in false },
      graphBlock: { did in
        graphBlockedDIDs.append(did)
        return true
      }
    )

    #expect(blocked)
    #expect(graphBlockedDIDs == ["did:plc:harasser"])
  }

  @MainActor
  @Test("Block fallback skips duplicate ATProto block when already blocking")
  func blockFallbackSkipsDuplicateBlock() async throws {
    var graphBlockCalled = false

    let blocked = try await AppState.executeAccountBlock(
      did: "did:plc:harasser",
      tryMLSBlock: { _ in false },
      isBlocking: { _ in true },
      graphBlock: { _ in
        graphBlockCalled = true
        return true
      }
    )

    #expect(blocked)
    #expect(!graphBlockCalled)
  }

  @MainActor
  @Test("On-demand MLS block propagates errors without falling back to graph block")
  func onDemandMLSBlockPropagatesErrors() async {
    var graphBlockCalled = false

    await #expect(throws: StubSafetyError.failed) {
      _ = try await AppState.executeAccountBlock(
        did: "did:plc:harasser",
        tryMLSBlock: { _ in throw StubSafetyError.failed },
        isBlocking: { _ in false },
        graphBlock: { _ in
          graphBlockCalled = true
          return true
        }
      )
    }
    #expect(!graphBlockCalled)
  }

  @MainActor
  @Test("Encrypted Circle removal authorizes before removing and refreshes attention")
  func encryptedCircleRemovalAuthorizesAndRefreshesAttention() async {
    var steps: [String] = []

    let outcome = await CircleReportView.executeMemberRemoval(
      isEncrypted: true,
      ensureEncryptedPermission: { steps.append("authorize") },
      removeMember: { steps.append("remove") },
      refreshAttention: { steps.append("attention") },
      authorizationFailureMessage: { _ in "Auth failed" },
      removalFailureMessage: { _ in "Remove failed" }
    )

    #expect(outcome == .removed)
    #expect(steps == ["authorize", "remove", "attention"])
  }

  @MainActor
  @Test("Encrypted Circle removal handles cancellation and account state changes quietly")
  func encryptedCircleRemovalHandlesQuietAbortErrors() async {
    let quietErrors: [Error] = [
      CancellationError(),
      GatewayPermissionError.cancelled,
      GatewayPermissionError.stateChanged
    ]

    for error in quietErrors {
      var removeCalled = false
      var attentionCalled = false

      let outcome = await CircleReportView.executeMemberRemoval(
        isEncrypted: true,
        ensureEncryptedPermission: { throw error },
        removeMember: { removeCalled = true },
        refreshAttention: { attentionCalled = true },
        authorizationFailureMessage: { _ in "Auth failed" },
        removalFailureMessage: { _ in "Remove failed" }
      )

      #expect(outcome == .cancelled)
      #expect(!removeCalled)
      #expect(!attentionCalled)
    }
  }

  @MainActor
  @Test("Encrypted Circle removal surfaces authorization errors without removing")
  func encryptedCircleRemovalSurfacesAuthorizationError() async {
    var removeCalled = false
    var attentionCalled = false

    let outcome = await CircleReportView.executeMemberRemoval(
      isEncrypted: true,
      ensureEncryptedPermission: { throw StubSafetyError.failed },
      removeMember: { removeCalled = true },
      refreshAttention: { attentionCalled = true },
      authorizationFailureMessage: { _ in "Auth failed" },
      removalFailureMessage: { _ in "Remove failed" }
    )

    #expect(outcome == .authorizationFailed("Auth failed"))
    #expect(!removeCalled)
    #expect(!attentionCalled)
  }

  @MainActor
  @Test("Encrypted Circle removal refreshes attention when removal fails after authorization")
  func encryptedCircleRemovalRefreshesAttentionOnRemovalFailure() async {
    var steps: [String] = []

    let outcome = await CircleReportView.executeMemberRemoval(
      isEncrypted: true,
      ensureEncryptedPermission: { steps.append("authorize") },
      removeMember: {
        steps.append("remove")
        throw StubSafetyError.failed
      },
      refreshAttention: { steps.append("attention") },
      authorizationFailureMessage: { _ in "Auth failed" },
      removalFailureMessage: { _ in "Remove failed" }
    )

    #expect(outcome == .removalFailed("Remove failed"))
    #expect(steps == ["authorize", "remove", "attention"])
  }

  @MainActor
  @Test("Standard Circle removal skips encrypted permission check and attention refresh")
  func standardCircleRemovalSkipsEncryptionGuards() async {
    var steps: [String] = []

    let outcome = await CircleReportView.executeMemberRemoval(
      isEncrypted: false,
      ensureEncryptedPermission: { steps.append("authorize") },
      removeMember: { steps.append("remove") },
      refreshAttention: { steps.append("attention") },
      authorizationFailureMessage: { _ in "Auth failed" },
      removalFailureMessage: { _ in "Remove failed" }
    )

    #expect(outcome == .removed)
    #expect(steps == ["remove"])
  }
}
