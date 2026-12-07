import Foundation
import Petrel
import PetrelCatbird
import Testing
@testable import Catbird

@Suite("Ask Catbird Wave 4 UI Tests")
@MainActor
struct AskCatbirdWave4UITests {

  @Test("Composer Writing Tools eligibility enforces public destination, setting, age access, and thresholds")
  func composerWritingToolsEligibility() throws {
    let circle = CircleDestination.circle(BlueCatbirdCircleDefs.CircleSummary(
      uri: try SpaceRef(uriString: "at:space/did:plc:alice/blue.catbird.circle.encrypted/3enc"),
      circleId: try TID(tidString: "3l7familycirc"),
      name: "Friends",
      owner: try DID(didString: "did:plc:alice"),
      memberCount: 3,
      muted: nil
    ))

    #expect(ComposerWritingToolsEligibility.canUseWritingTools(
      isCopilotAvailable: true,
      isSettingEnabled: true,
      destination: .public,
      accountDID: "did:plc:alice",
      isAccountSwitchSuspended: false,
      allowsGeneralContent: true
    ))
    #expect(!ComposerWritingToolsEligibility.canUseWritingTools(
      isCopilotAvailable: true,
      isSettingEnabled: true,
      destination: circle,
      accountDID: "did:plc:alice",
      isAccountSwitchSuspended: false,
      allowsGeneralContent: true
    ))
    #expect(!ComposerWritingToolsEligibility.canUseWritingTools(
      isCopilotAvailable: true,
      isSettingEnabled: false,
      destination: .public,
      accountDID: "did:plc:alice",
      isAccountSwitchSuspended: false,
      allowsGeneralContent: true
    ))
    #expect(!ComposerWritingToolsEligibility.canUseWritingTools(
      isCopilotAvailable: true,
      isSettingEnabled: true,
      destination: .public,
      accountDID: "did:plc:alice",
      isAccountSwitchSuspended: true,
      allowsGeneralContent: true
    ))
    #expect(!ComposerWritingToolsEligibility.canUseWritingTools(
      isCopilotAvailable: true,
      isSettingEnabled: true,
      destination: .public,
      accountDID: "did:plc:alice",
      isAccountSwitchSuspended: false,
      allowsGeneralContent: false
    ))

    #expect(!ComposerWritingToolsEligibility.canTighten(characterCount: 180))
    #expect(ComposerWritingToolsEligibility.canTighten(characterCount: 181))
    #expect(!ComposerWritingToolsEligibility.canSplitIntoThread(characterCount: 240, allowsThreads: true))
    #expect(ComposerWritingToolsEligibility.canSplitIntoThread(characterCount: 241, allowsThreads: true))
    #expect(!ComposerWritingToolsEligibility.canSplitIntoThread(characterCount: 350, allowsThreads: false))
    #expect(!ComposerWritingToolsEligibility.showsOverflowRescueChips(canUseTools: true, characterCount: 300))
    #expect(ComposerWritingToolsEligibility.showsOverflowRescueChips(canUseTools: true, characterCount: 301))
    #expect(!ComposerWritingToolsEligibility.showsOverflowRescueChips(canUseTools: false, characterCount: 350))

    #expect(ComposerWritingToolsEligibility.canSummarizeAttachedLink(
      selectedEmbedURL: "https://catbird.blue/article",
      hasURLCard: true
    ))
    #expect(!ComposerWritingToolsEligibility.canSummarizeAttachedLink(
      selectedEmbedURL: "https://catbird.blue/article",
      hasURLCard: false
    ))
    #expect(!ComposerWritingToolsEligibility.canSummarizeAttachedLink(
      selectedEmbedURL: "http://127.0.0.1/secret",
      hasURLCard: true
    ))
  }

  @Test("ComposerWritingToolsApplier registers UndoManager snapshots for both single-post rewrite and 1-post to thread split")
  func composerWritingToolsUndoRedoRoundTrip() async {
    let client = await ATProtoClient(baseURL: URL(string: "https://ask-catbird-wave4-test.invalid")!)
    let appState = AppState(userDID: "did:plc:wave4undo", client: client)
    let vm = PostComposerViewModel(appState: appState)
    let undoManager = UndoManager()
    undoManager.groupsByEvent = false

    let originalDraft = String(repeating: "Testing thread split undo behavior. ", count: 12)
    vm.postText = originalDraft
    #expect(!vm.isThreadMode)
    #expect(vm.threadEntries.count == 1)

    // 1. Apply single-post tighten and verify Undo + Redo.
    undoManager.beginUndoGrouping()
    ComposerWritingToolsApplier.apply(
      .singlePost("Tightened draft.", route: .privateCloudCompute),
      to: vm,
      undoManager: undoManager
    )
    undoManager.endUndoGrouping()
    #expect(vm.postText == "Tightened draft.")
    #expect(!vm.isThreadMode)

    undoManager.undo()
    #expect(vm.postText == originalDraft)
    #expect(!vm.isThreadMode)

    undoManager.redo()
    #expect(vm.postText == "Tightened draft.")

    // Reset back to original draft and apply 1-post → 3-post thread split.
    undoManager.undo()
    #expect(vm.postText == originalDraft)

    undoManager.beginUndoGrouping()
    ComposerWritingToolsApplier.apply(
      .thread(["Post one of three.", "Post two of three.", "Post three of three."], route: .privateCloudCompute),
      to: vm,
      undoManager: undoManager
    )
    undoManager.endUndoGrouping()
    #expect(vm.isThreadMode)
    #expect(vm.isThread)
    #expect(vm.threadEntries.count == 3)
    #expect(vm.threadEntries.map(\.text) == ["Post one of three.", "Post two of three.", "Post three of three."])
    #expect(vm.postText == "Post one of three.")

    // Undo restores exact single-post pre-apply state verbatim.
    undoManager.undo()
    #expect(!vm.isThreadMode)
    #expect(!vm.isThread)
    #expect(vm.threadEntries.count == 1)
    #expect(vm.postText == originalDraft)

    // Redo restores the 3-post thread split.
    undoManager.redo()
    #expect(vm.isThreadMode)
    #expect(vm.threadEntries.count == 3)
    #expect(vm.threadEntries.map(\.text) == ["Post one of three.", "Post two of three.", "Post three of three."])
  }

  @Test("Opt-in thread digest pill enforces public visibility, opt-in setting, reply thresholds, and builds zero-regeneration seedTurns")
  func threadDigestEligibilityAndSeedTurns() throws {
    let circleContext = PostVisibilityContext.circle(BlueCatbirdCircleDefs.CircleSummary(
      uri: try SpaceRef(uriString: "at:space/did:plc:alice/blue.catbird.circle.encrypted/3enc"),
      circleId: try TID(tidString: "3l7familycirc"),
      name: "Inner Circle",
      owner: try DID(didString: "did:plc:alice"),
      memberCount: 5,
      muted: nil
    ))

    #expect(!AskCatbirdThreadDigestPolicy.isEligible(
      visibilityContext: .public,
      isCopilotAvailable: true,
      isSettingEnabled: false,
      accountDID: "did:plc:alice",
      isAccountSwitchSuspended: false,
      allowsGeneralContent: true,
      replyCount: 30,
      opThreadPostCount: 1
    ))
    #expect(!AskCatbirdThreadDigestPolicy.isEligible(
      visibilityContext: circleContext,
      isCopilotAvailable: true,
      isSettingEnabled: true,
      accountDID: "did:plc:alice",
      isAccountSwitchSuspended: false,
      allowsGeneralContent: true,
      replyCount: 30,
      opThreadPostCount: 8
    ))
    #expect(!AskCatbirdThreadDigestPolicy.isEligible(
      visibilityContext: .public,
      isCopilotAvailable: true,
      isSettingEnabled: true,
      accountDID: "did:plc:alice",
      isAccountSwitchSuspended: false,
      allowsGeneralContent: true,
      replyCount: 11,
      opThreadPostCount: 5
    ))
    #expect(AskCatbirdThreadDigestPolicy.isEligible(
      visibilityContext: .public,
      isCopilotAvailable: true,
      isSettingEnabled: true,
      accountDID: "did:plc:alice",
      isAccountSwitchSuspended: false,
      allowsGeneralContent: true,
      replyCount: 12,
      opThreadPostCount: 1
    ))
    #expect(AskCatbirdThreadDigestPolicy.isEligible(
      visibilityContext: .public,
      isCopilotAvailable: true,
      isSettingEnabled: true,
      accountDID: "did:plc:alice",
      isAccountSwitchSuspended: false,
      allowsGeneralContent: true,
      replyCount: 2,
      opThreadPostCount: 6
    ))

    #expect(AskCatbirdThreadDigestPolicy.collapsedTitle(replyCount: 24, opThreadPostCount: 1) == "Summarize 24 replies")
    #expect(AskCatbirdThreadDigestPolicy.collapsedTitle(replyCount: 3, opThreadPostCount: 7) == "Summarize 7-post thread")

    let source = CopilotSource(label: "@alice.bsky.social", uri: "at://did:plc:alice/app.bsky.feed.post/1")
    let turns = AskCatbirdThreadDigestPolicy.seedTurnsForHandoff(
      digestText: "• Point one\n• Point two",
      sources: [source],
      route: .privateCloudCompute
    )
    #expect(turns.count == 2)
    #expect(turns[0].role == .user)
    #expect(turns[1].role == .assistant)
    #expect(turns[1].text == "• Point one\n• Point two")
    #expect(turns[1].route == .privateCloudCompute)
    #expect(turns[1].sources == [source])
    #expect(AskCatbirdThreadDigestPolicy.seedTurnsForHandoff(digestText: "   ", sources: [], route: nil).isEmpty)
  }

  @Test("Opt-in Catch-Up policy respects settings, 8-hour absence window, unread count, and dismissal")
  func catchUpPolicyAndRecentCount() {
    let suiteName = "AskCatbirdWave4CatchUp.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let settings = AskCatbirdSettings(defaults: defaults)
    let accountDID = "did:plc:catchup"
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    settings.recordFeedVisit(for: accountDID, at: now.addingTimeInterval(-9 * 3600))
    // Default is OFF.
    #expect(!AskCatbirdCatchUpPolicy.isEligible(
      isCopilotAvailable: true,
      settings: settings,
      accountDID: accountDID,
      isAccountSwitchSuspended: false,
      allowsGeneralContent: true,
      unreadCount: 25,
      now: now
    ))

    settings.offerCatchUpAfterTimeAway = true
    #expect(AskCatbirdCatchUpPolicy.isEligible(
      isCopilotAvailable: true,
      settings: settings,
      accountDID: accountDID,
      isAccountSwitchSuspended: false,
      allowsGeneralContent: true,
      unreadCount: 25,
      now: now
    ))

    settings.dismissCatchUp(for: accountDID, at: now)
    #expect(!AskCatbirdCatchUpPolicy.isEligible(
      isCopilotAvailable: true,
      settings: settings,
      accountDID: accountDID,
      isAccountSwitchSuspended: false,
      allowsGeneralContent: true,
      unreadCount: 25,
      now: now.addingTimeInterval(60)
    ))

    let postDates = [
      now.addingTimeInterval(-1 * 3600),
      now.addingTimeInterval(-7 * 3600),
      now.addingTimeInterval(-10 * 3600)
    ]
    #expect(AskCatbirdCatchUpPolicy.recentPostCount(in: postDates, now: now) == 2)
  }

  @Test("SceneRoute openCopilot policy enforces account identity, age access, and SSRF fail-closed URL validation")
  func sceneRouteOpenCopilotPolicy() {
    #expect(AskCatbirdSceneRoutePolicy.canDeliverCopilotRoute(
      isCopilotAvailable: true,
      appStateUserDID: "did:plc:alice",
      sceneAccountDID: "did:plc:alice",
      isAccountSwitchSuspended: false,
      allowsGeneralContent: true
    ))
    #expect(!AskCatbirdSceneRoutePolicy.canDeliverCopilotRoute(
      isCopilotAvailable: true,
      appStateUserDID: "did:plc:bob",
      sceneAccountDID: "did:plc:alice",
      isAccountSwitchSuspended: false,
      allowsGeneralContent: true
    ))
    #expect(!AskCatbirdSceneRoutePolicy.canDeliverCopilotRoute(
      isCopilotAvailable: true,
      appStateUserDID: "did:plc:alice",
      sceneAccountDID: "did:plc:alice",
      isAccountSwitchSuspended: true,
      allowsGeneralContent: true
    ))
    #expect(!AskCatbirdSceneRoutePolicy.canDeliverCopilotRoute(
      isCopilotAvailable: true,
      appStateUserDID: "did:plc:alice",
      sceneAccountDID: "did:plc:alice",
      isAccountSwitchSuspended: false,
      allowsGeneralContent: false
    ))

    #expect(AskCatbirdSceneRoutePolicy.deliveryPlan(prompt: nil, attachedURL: nil)
      == .present(initialPrompt: nil, autoSend: false))
    #expect(AskCatbirdSceneRoutePolicy.deliveryPlan(prompt: "  What is trending?  ", attachedURL: nil)
      == .present(initialPrompt: "What is trending?", autoSend: true))
    #expect(AskCatbirdSceneRoutePolicy.deliveryPlan(
      prompt: "Summarize this",
      attachedURL: URL(string: "https://catbird.blue/news")
    ) == .present(initialPrompt: "Summarize this\n\nhttps://catbird.blue/news", autoSend: true))
    #expect(AskCatbirdSceneRoutePolicy.deliveryPlan(
      prompt: nil,
      attachedURL: URL(string: "https://catbird.blue/news")
    ) == .present(initialPrompt: "Tell me about https://catbird.blue/news", autoSend: true))
    #expect(AskCatbirdSceneRoutePolicy.deliveryPlan(
      prompt: "Check this",
      attachedURL: URL(string: "http://127.0.0.1/admin")
    ) == .reject)
    #expect(AskCatbirdSceneRoutePolicy.deliveryPlan(
      prompt: nil,
      attachedURL: URL(string: "http://169.254.169.254/latest/meta-data")
    ) == .reject)
  }
}
