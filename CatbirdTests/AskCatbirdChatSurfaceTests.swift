import CoreGraphics
import Foundation
import ImageIO
import Petrel
import Testing
import UniformTypeIdentifiers
@testable import Catbird

@Suite("Ask Catbird Chat Surface Tests")
@MainActor
struct AskCatbirdChatSurfaceTests {
  @Test("Every CopilotContext case produces a specific header title and symbol")
  func richContextHeadersNeverUseGenericFallback() {
    let postURI = "at://did:plc:alice/app.bsky.feed.post/1"
    let avatarURL = URL(string: "https://cdn.bsky.app/img/avatar/plain/did:plc:alice/cid@jpeg")
    let evidence = CopilotPostEvidence(
      selectedPost: CopilotPostEvidence.Post(
        uri: postURI,
        cid: "cid1",
        authorDID: "did:plc:alice",
        authorHandle: "alice.bsky.social",
        authorName: "Alice",
        text: "Hello world",
        authorAvatarURL: avatarURL
      ),
      quotedPosts: [],
      coverage: []
    )

    let cases: [(CopilotContext, AskCatbirdContextPreview?, String, String)] = [
      (.post(uri: postURI, cid: "cid1", authorDID: "did:plc:alice", text: "Hello world", evidence: evidence), nil, "Selected post", "text.bubble"),
      (.thread(anchorURI: postURI), AskCatbirdContextPreview(subtitle: "@alice.bsky.social", excerpt: "Root post", countLabel: "24 replies"), "Thread", "bubble.left.and.bubble.right"),
      (.profile(did: "did:plc:alice", handle: "alice.bsky.social", displayName: "Alice"), AskCatbirdContextPreview(avatarURL: avatarURL, excerpt: "Protocol engineer"), "Profile", "person.crop.circle"),
      (.feed(uri: "at://did:plc:creator/app.bsky.feed.generator/dev", name: "ATProto Dev"), AskCatbirdContextPreview(subtitle: "by @pfrazee.com", excerpt: "Protocol updates"), "Feed", "number"),
      (.topic(name: "Swift 6", description: "Concurrency updates", link: "/topic/swift"), nil, "Trending topic", "flame"),
      (.search(query: "atproto sync"), nil, "Search", "magnifyingglass"),
      (.smartFilter(id: UUID(), name: "Calm Home"), AskCatbirdContextPreview(badgeText: "Active"), "Smart filter", "line.3.horizontal.decrease.circle")
    ]

    for (context, preview, expectedTitle, expectedSymbol) in cases {
      let presentation = AskCatbirdContextPresentation(context: context, preview: preview)
      #expect(presentation.title == expectedTitle)
      #expect(presentation.symbol == expectedSymbol)
      #expect(presentation.title != "Selected context")
      #expect(presentation.symbol != "scope")
    }

    let postPresentation = AskCatbirdContextPresentation(
      context: .post(uri: postURI, cid: "cid1", authorDID: "did:plc:alice", text: "Hello world", evidence: evidence)
    )
    #expect(postPresentation.avatarURL == avatarURL)
  }

  @Test("Starter prompts distinguish immediate-send questions from fill-in prompts")
  func starterPromptsImmediateVsFillIn() {
    let promptA = AskCatbirdStarterPrompt("Explain this thread")
    let promptB = AskCatbirdStarterPrompt("Help me draft a reply…")
    #expect(promptA.sendsImmediately)
    #expect(!promptB.sendsImmediately)

    let postStarters = AskCatbirdStarterPrompt.defaults(for: .thread(anchorURI: "at://did:plc:a/app.bsky.feed.post/1"))
    #expect((2...4).contains(postStarters.count))
    #expect(postStarters.contains { $0.sendsImmediately })
    #expect(postStarters.contains { !$0.sendsImmediately })
  }

  @Test("Recovery helper restores prompt only when composer is empty and offers on-device retry only for PCC failures")
  func recoveryHelperRestoresPromptAndPreservesRoutePreference() {
    #expect(
      CopilotTurnRecoveryHelper.restoredPrompt(submitted: "What happened here?", currentComposerText: "")
        == "What happened here?"
    )
    #expect(
      CopilotTurnRecoveryHelper.restoredPrompt(submitted: "What happened here?", currentComposerText: "   \n ")
        == "What happened here?"
    )
    #expect(
      CopilotTurnRecoveryHelper.restoredPrompt(submitted: "Old prompt", currentComposerText: "New typed prompt")
        == "New typed prompt"
    )

    let pccNetworkRecovery = CopilotTurnRecoveryHelper.recoveryState(
      submittedPrompt: "Summarize this",
      attemptedRoute: .privateCloudCompute,
      error: CopilotCloudTurnError.networkFailure,
      selectedImageID: nil
    )
    #expect(pccNetworkRecovery.canRetry)
    #expect(pccNetworkRecovery.canRetryOnDevice)

    let pccQuotaRecovery = CopilotTurnRecoveryHelper.recoveryState(
      submittedPrompt: "Summarize this",
      attemptedRoute: .privateCloudCompute,
      error: CopilotCloudTurnError.quotaReached(resetDate: nil),
      selectedImageID: nil
    )
    #expect(pccQuotaRecovery.canRetry)
    #expect(pccQuotaRecovery.canRetryOnDevice)

    let onDeviceRecovery = CopilotTurnRecoveryHelper.recoveryState(
      submittedPrompt: "Summarize this",
      attemptedRoute: .onDevice,
      error: CopilotCloudTurnError.networkFailure,
      selectedImageID: nil
    )
    #expect(onDeviceRecovery.canRetry)
    #expect(!onDeviceRecovery.canRetryOnDevice)

    // Verify per-turn route override never mutates CopilotRoutePreference.
    let suite = UserDefaults(suiteName: "AskCatbirdChatSurfaceTests.\(UUID())")!
    let preference = CopilotRoutePreference(defaults: suite)
    let selectable = CopilotCloudStatus(unavailableReason: nil, quota: .available, canRequestMoreQuota: false)
    let effectiveOverride = CopilotTurnRecoveryHelper.effectiveRouteForTurn(
      accountDID: "did:plc:alice",
      preference: preference,
      cloudStatus: selectable,
      routeOverride: .onDevice,
      selectedImageID: nil
    )
    #expect(effectiveOverride == .onDevice)
    #expect(preference.storedRoute(for: "did:plc:alice") == nil)
    #expect(preference.resolvedRoute(for: "did:plc:alice", cloudStatus: selectable) == .privateCloudCompute)
  }

  @Test("Bounded cloud status wait times out promptly and returns fetched value when fast")
  func boundedCloudStatusWait() async {
    let expected = CopilotCloudStatus(unavailableReason: nil, quota: .available, canRequestMoreQuota: false)
    let fast = await CopilotTurnRecoveryHelper.awaitBoundedCloudStatus(timeout: .milliseconds(250)) {
      expected
    }
    #expect(fast == expected)

    let start = ContinuousClock.now
    let timedOut = await CopilotTurnRecoveryHelper.awaitBoundedCloudStatus(timeout: .milliseconds(80)) {
      try? await Task.sleep(for: .seconds(5))
      return expected
    }
    let elapsed = ContinuousClock.now - start
    #expect(timedOut == nil)
    #expect(elapsed < .milliseconds(500))
  }

  @Test("Host action callbacks are bypassed when activeContext switches away from initialContext")
  func hostCallbackPolicyBlocksConfusedDeputyAfterHistorySwitch() {
    let profileA = CopilotContext.profile(did: "did:plc:alice", handle: "alice.bsky.social", displayName: "Alice")
    let profileB = CopilotContext.profile(did: "did:plc:bob", handle: "bob.bsky.social", displayName: "Bob")
    let postLegacy = CopilotContext.post(uri: "at://did:plc:alice/app.bsky.feed.post/1", cid: nil, authorDID: "did:plc:alice", text: "Hi")
    let postHydrated = CopilotContext.post(uri: "at://did:plc:alice/app.bsky.feed.post/1", cid: "cid1", authorDID: "did:plc:alice", text: "Hi")

    #expect(AskCatbirdHostCallbackPolicy.permitsHostCallback(initialContext: profileA, activeContext: profileA))
    #expect(AskCatbirdHostCallbackPolicy.permitsHostCallback(initialContext: postHydrated, activeContext: postLegacy))
    #expect(!AskCatbirdHostCallbackPolicy.permitsHostCallback(initialContext: profileA, activeContext: profileB))
    #expect(!AskCatbirdHostCallbackPolicy.permitsHostCallback(initialContext: profileA, activeContext: postHydrated))
    #expect(!AskCatbirdHostCallbackPolicy.permitsHostCallback(initialContext: profileA, activeContext: profileA, targetOrigin: .discoveredInTurn))
    #expect(!AskCatbirdHostCallbackPolicy.permitsHostCallback(initialContext: profileA, activeContext: profileA, targetOrigin: .attachedContext, hasSecondaryTarget: true))
    #expect(AskCatbirdHostCallbackPolicy.permitsHostCallback(initialContext: profileA, activeContext: profileA, targetOrigin: .attachedContext))
  }

  @Test("3D companion bird is hidden whenever an error or unavailability state is active")
  func companionBirdHiddenAlongsideErrors() {
    #expect(AskCatbirdEmptyState.showsCompanionBird(unavailableMessage: nil, hasActiveError: false))
    #expect(!AskCatbirdEmptyState.showsCompanionBird(unavailableMessage: "Apple Intelligence is off", hasActiveError: false))
    #expect(!AskCatbirdEmptyState.showsCompanionBird(unavailableMessage: nil, hasActiveError: true))
    #expect(!AskCatbirdEmptyState.showsCompanionBird(unavailableMessage: "Unavailable", hasActiveError: true))

    #expect(AskCatbirdHistorySheet.showsEmptyBirdState(isLoading: false, allSummariesEmpty: true, trimmedQuery: "", errorMessage: nil))
    #expect(!AskCatbirdHistorySheet.showsEmptyBirdState(isLoading: false, allSummariesEmpty: true, trimmedQuery: "", errorMessage: "Corrupt history"))
    #expect(!AskCatbirdHistorySheet.showsEmptyBirdState(isLoading: false, allSummariesEmpty: true, trimmedQuery: "swift", errorMessage: nil))
    #expect(!AskCatbirdHistorySheet.showsEmptyBirdState(isLoading: true, allSummariesEmpty: true, trimmedQuery: "", errorMessage: nil))
  }

  @Test("Wave 2 personal contexts produce specific headers, symbols, and starter prompts")
  func wave2PersonalContextPresentationsAndStarters() {
    let cases: [(CopilotContext, AskCatbirdContextPreview?, String, String)] = [
      (.general, nil, "Ask Catbird", "text.bubble"),
      (.notifications(filter: "mentions"), AskCatbirdContextPreview(countLabel: "5 unread"), "Notifications", "bell"),
      (.bookmarks, AskCatbirdContextPreview(countLabel: "18 saved"), "Bookmarks", "bookmark"),
      (.list(uri: "at://did:plc:alice/app.bsky.graph.list/dev", name: "iOS Devs", description: "Swift builders"), nil, "List", "list.bullet.rectangle"),
      (.starterPack(uri: "at://did:plc:alice/app.bsky.graph.starterpack/pack", name: "Swift Pack", creatorHandle: "alice.bsky.social"), nil, "Starter pack", "person.3")
    ]

    for (context, preview, expectedTitle, expectedSymbol) in cases {
      let presentation = AskCatbirdContextPresentation(context: context, preview: preview)
      #expect(presentation.title == expectedTitle)
      #expect(presentation.symbol == expectedSymbol)
      let starters = AskCatbirdStarterPrompt.defaults(for: context)
      #expect((3...4).contains(starters.count))
    }

    let generalStarters = AskCatbirdStarterPrompt.defaults(for: .general)
    #expect(generalStarters.contains { !$0.sendsImmediately })
    #expect(generalStarters.contains { $0.sendsImmediately })
  }

  @Test("Expanding a reply post resolves canonical rootURI instead of reply URI")
  func expandPostToThreadUsesRootURI() {
    let replyURI = "at://did:plc:bob/app.bsky.feed.post/reply1"
    let rootURI = "at://did:plc:alice/app.bsky.feed.post/root1"

    let replyWithRoot = CopilotPostEvidence(
      selectedPost: CopilotPostEvidence.Post(
        uri: replyURI,
        authorDID: "did:plc:bob",
        text: "Replying",
        replyToURI: rootURI,
        rootURI: rootURI
      ),
      quotedPosts: [],
      coverage: []
    )
    let standalonePost = CopilotPostEvidence(
      selectedPost: CopilotPostEvidence.Post(
        uri: rootURI,
        authorDID: "did:plc:alice",
        text: "Root"
      ),
      quotedPosts: [],
      coverage: []
    )

    #expect(
      AskCatbirdHostCallbackPolicy.threadAnchorURI(
        for: .post(uri: replyURI, cid: nil, authorDID: "did:plc:bob", text: "Replying", evidence: replyWithRoot)
      ) == rootURI
    )
    #expect(
      AskCatbirdHostCallbackPolicy.threadAnchorURI(
        for: .post(uri: rootURI, cid: nil, authorDID: "did:plc:alice", text: "Root", evidence: standalonePost)
      ) == nil
    )
  }

  @Test("Thread context with anchor evidence populates rich author, avatar, and excerpt without preview")
  func threadContextWithEvidencePopulatesRichHeader() {
    let anchorURI = "at://did:plc:alice/app.bsky.feed.post/thread1"
    let avatarURL = URL(string: "https://cdn.bsky.app/img/avatar/plain/did:plc:alice/cid@jpeg")
    let evidence = CopilotPostEvidence(
      selectedPost: CopilotPostEvidence.Post(
        uri: anchorURI,
        cid: "cid-thread-1",
        authorDID: "did:plc:alice",
        authorHandle: "alice.bsky.social",
        authorName: "Alice",
        text: "Why Liquid Glass works best when chrome stays light.",
        media: [.init(kind: .image, altText: "Screenshot of floating bar")],
        authorAvatarURL: avatarURL
      ),
      quotedPosts: [],
      coverage: []
    )

    let presentation = AskCatbirdContextPresentation(
      context: .thread(anchorURI: anchorURI, evidence: evidence)
    )
    #expect(presentation.title == "Thread")
    #expect(presentation.author == "Alice")
    #expect(presentation.subtitle == "@alice.bsky.social")
    #expect(presentation.avatarURL == avatarURL)
    #expect(presentation.excerpt.contains("Liquid Glass"))
    #expect(presentation.attachmentSummary == "1 image")
  }

  @Test("PCC Vision First keeps PCC route when images are attached and omits duplicate on-device retry after guardrail fallback")
  func pccVisionFirstAndSafetyFallbackRecoveryState() {
    let suite = UserDefaults(suiteName: "AskCatbirdChatSurfaceTests.Vision.\(UUID())")!
    let preference = CopilotRoutePreference(defaults: suite)
    let selectable = CopilotCloudStatus(unavailableReason: nil, quota: .available, canRequestMoreQuota: false)

    // Auto-attached images must NOT silently hijack a PCC turn to on-device.
    let routeWithImage = CopilotTurnRecoveryHelper.effectiveRouteForTurn(
      accountDID: "did:plc:alice",
      preference: preference,
      cloudStatus: selectable,
      routeOverride: nil,
      selectedImageID: "image-1"
    )
    #expect(routeWithImage == .privateCloudCompute)

    // Normal PCC failure with images still offers Retry On Device.
    let pccImageFailure = CopilotTurnRecoveryHelper.recoveryState(
      submittedPrompt: "Describe these photos",
      attemptedRoute: .privateCloudCompute,
      error: CopilotCloudTurnError.networkFailure,
      selectedImageIDs: ["image-1", "image-2"]
    )
    #expect(pccImageFailure.canRetry)
    #expect(pccImageFailure.canRetryOnDevice)
    #expect(pccImageFailure.selectedImageIDs == ["image-1", "image-2"])

    // A failure that already ran on-device must not offer Retry On Device again.
    let guardrailExhausted = CopilotTurnRecoveryHelper.recoveryState(
      submittedPrompt: "Explain this post",
      attemptedRoute: .privateCloudCompute,
      error: CopilotCloudTurnError.safetyBlockedRetryFailed(.onDeviceSafetyBlocked),
      selectedImageIDs: []
    )
    #expect(guardrailExhausted.canRetry)
    #expect(!guardrailExhausted.canRetryOnDevice)
    #expect(!guardrailExhausted.isQuotaReached)

    // After the narrowed PCC retry is blocked too, the manual on-device button stays available.
    let narrowingExhausted = CopilotTurnRecoveryHelper.recoveryState(
      submittedPrompt: "What are people saying?",
      attemptedRoute: .privateCloudCompute,
      error: CopilotCloudTurnError.safetyBlockedAfterNarrowing,
      selectedImageIDs: []
    )
    #expect(narrowingExhausted.canRetryOnDevice)
    #expect(!narrowingExhausted.isQuotaReached)

    let quotaReached = CopilotTurnRecoveryHelper.recoveryState(
      submittedPrompt: "What are people saying?",
      attemptedRoute: .privateCloudCompute,
      error: CopilotCloudTurnError.quotaReached(resetDate: nil),
      selectedImageIDs: []
    )
    #expect(quotaReached.isQuotaReached)
    #expect(quotaReached.canRetryOnDevice)
  }

  @Test("Composite moderation source falls back from mismatched reply host source to hydrated thread root source")
  func compositeModerationSourceFallsBackToHydratedThreadRoot() throws {
    let viewerDID = RenderingFixtures.viewerDID
    let policy = RenderingFixtures.policy()
    let rootURI = "at://\(RenderingFixtures.authorDID)/app.bsky.feed.post/root1"
    let replyURI = "at://\(RenderingFixtures.authorDID)/app.bsky.feed.post/reply1"

    let rootPost = try RenderingFixtures.post(uri: rootURI, embed: RenderingFixtures.imageEmbed)
    let replyPost = try RenderingFixtures.post(uri: replyURI, embed: RenderingFixtures.imageEmbed)
    let rootContext = CopilotContext.thread(
      anchorURI: rootURI,
      evidence: CopilotPostEvidenceBuilder.build(rootPost)
    )

    let replyHostSource = CopilotImageModerationSource { context, accountDID in
      CopilotImageModerationSnapshot.make(
        context: context,
        accountDID: accountDID,
        accountRevision: 1,
        clientID: nil,
        post: replyPost,
        policy: policy,
        revealedFilter: nil
      )
    }
    let hydratedRootSource = CopilotImageModerationSource { context, accountDID in
      CopilotImageModerationSnapshot.make(
        context: context,
        accountDID: accountDID,
        accountRevision: 1,
        clientID: nil,
        post: rootPost,
        policy: policy,
        revealedFilter: nil
      )
    }

    // Reply-bound host source returns nil for rootContext; composed source must fall through to hydrated root.
    #expect(replyHostSource.read(rootContext, viewerDID) == nil)
    let composed = try #require(
      AskCatbirdImageModerationResolution.compose(
        hostSource: replyHostSource,
        permitsHostSource: true,
        fallbackSource: hydratedRootSource
      )
    )
    let resolved = try #require(composed.read(rootContext, viewerDID))
    #expect(resolved.context == rootContext)
    #expect(resolved.allows(ModerationRevealState()))

    // When permitsHostSource is false, host source is bypassed even when it matches.
    var hostCalled = false
    let countingHost = CopilotImageModerationSource { context, accountDID in
      hostCalled = true
      return hydratedRootSource.read(context, accountDID)
    }
    let fallbackOnly = try #require(
      AskCatbirdImageModerationResolution.compose(
        hostSource: countingHost,
        permitsHostSource: false,
        fallbackSource: hydratedRootSource
      )
    )
    #expect(fallbackOnly.read(rootContext, viewerDID) != nil)
    #expect(!hostCalled)
  }

  @Test("Context presentation suppresses concealed avatars and refuses unverified evidence avatars")
  func contextPresentationSuppressesConcealedAndUnverifiedAvatars() {
    let postURI = "at://did:plc:alice/app.bsky.feed.post/mod1"
    let rawAvatar = URL(string: "https://cdn.bsky.app/img/avatar/plain/did:plc:alice/raw@jpeg")!
    let vettedAvatar = URL(string: "https://cdn.bsky.app/img/avatar/plain/did:plc:alice/vetted@jpeg")!
    let evidence = CopilotPostEvidence(
      selectedPost: CopilotPostEvidence.Post(
        uri: postURI,
        cid: "cid-mod-1",
        authorDID: "did:plc:alice",
        authorHandle: "alice.bsky.social",
        authorName: "Alice",
        text: "Post body",
        authorAvatarURL: rawAvatar
      ),
      quotedPosts: [],
      coverage: []
    )
    let threadContext = CopilotContext.thread(anchorURI: postURI, evidence: evidence)
    let postContext = CopilotContext.post(
      uri: postURI,
      cid: "cid-mod-1",
      authorDID: "did:plc:alice",
      text: "Post body",
      evidence: evidence
    )

    // Concealed avatar strips both raw evidence avatar and preview avatar.
    let concealedThread = AskCatbirdContextPresentation(
      context: threadContext,
      preview: AskCatbirdContextPreview(avatarURL: vettedAvatar, subtitle: "@alice.bsky.social"),
      concealsAvatar: true,
      allowsUnverifiedEvidenceAvatar: true
    )
    let concealedPost = AskCatbirdContextPresentation(
      context: postContext,
      preview: AskCatbirdContextPreview(avatarURL: vettedAvatar, subtitle: "@alice.bsky.social"),
      concealsAvatar: true,
      allowsUnverifiedEvidenceAvatar: true
    )
    #expect(concealedThread.avatarURL == nil)
    #expect(concealedPost.avatarURL == nil)

    // Fail-closed when moderation snapshot is nil: stripped preview avatar stays nil (no fallback to raw evidence avatar).
    let strippedPreviewThread = AskCatbirdContextPresentation(
      context: threadContext,
      preview: AskCatbirdContextPreview(avatarURL: nil, subtitle: "@alice.bsky.social"),
      concealsAvatar: false,
      allowsUnverifiedEvidenceAvatar: false
    )
    let strippedPreviewPost = AskCatbirdContextPresentation(
      context: postContext,
      preview: nil,
      concealsAvatar: false,
      allowsUnverifiedEvidenceAvatar: false
    )
    #expect(strippedPreviewThread.avatarURL == nil)
    #expect(strippedPreviewPost.avatarURL == nil)

    // Explicitly vetted preview avatar still displays when unverified evidence avatars are disallowed.
    let vettedPreviewThread = AskCatbirdContextPresentation(
      context: threadContext,
      preview: AskCatbirdContextPreview(avatarURL: vettedAvatar, subtitle: "@alice.bsky.social"),
      concealsAvatar: false,
      allowsUnverifiedEvidenceAvatar: false
    )
    #expect(vettedPreviewThread.avatarURL == vettedAvatar)
  }

  @Test("Local photo loader applies EXIF orientation transform and caps thumbnail dimensions")
  func localImageLoaderAppliesEXIFOrientationTransform() throws {
    let rawWidth = 120
    let rawHeight = 80
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmapContext = try #require(
      CGContext(
        data: nil,
        width: rawWidth,
        height: rawHeight,
        bitsPerComponent: 8,
        bytesPerRow: rawWidth * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      )
    )
    let cgImage = try #require(bitmapContext.makeImage())

    let mutableData = NSMutableData()
    let destination = try #require(
      CGImageDestinationCreateWithData(mutableData, UTType.jpeg.identifier as CFString, 1, nil)
    )
    // EXIF orientation 6 (90° CW): a 120x80 landscape sensor frame represents an 80x120 portrait photo.
    let properties: [CFString: Any] = [kCGImagePropertyOrientation: 6]
    CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
    #expect(CGImageDestinationFinalize(destination))

    let decoded = try #require(AskCatbirdLocalImageLoader.decodeThumbnail(from: mutableData as Data))
    #expect(decoded.width == rawHeight)
    #expect(decoded.height == rawWidth)

    let capped = try #require(
      AskCatbirdLocalImageLoader.decodeThumbnail(from: mutableData as Data, maxPixelSize: 60)
    )
    #expect(max(capped.width, capped.height) <= 60)
    #expect(capped.height > capped.width)
  }

  @Test("Search handoff to Ask Catbird prefills composer without auto-sending and preserves search context")
  func searchHandoffPrefillsAndPreservesSearchContext() {
    let launch = AskCatbirdSearchHandoff.makeLaunch(
      query: "  Rubio  ",
      prefillPrompt: "  Rubio  ",
      autoSend: false
    )
    #expect(launch.context == .search(query: "Rubio"))
    #expect(launch.initialPrompt == "Rubio")
    #expect(!launch.autoSend)

    let promptOnly = AskCatbirdSearchHandoff.makeLaunch(
      query: "",
      prefillPrompt: "Swift 6 concurrency",
      autoSend: false
    )
    #expect(promptOnly.context == .search(query: "Swift 6 concurrency"))
    #expect(promptOnly.initialPrompt == "Swift 6 concurrency")
    #expect(!promptOnly.autoSend)

    let emptyLaunch = AskCatbirdSearchHandoff.makeLaunch(query: "   ", prefillPrompt: nil, autoSend: false)
    #expect(emptyLaunch.context == .general)
    #expect(emptyLaunch.initialPrompt == nil)
    #expect(!emptyLaunch.autoSend)
  }

  @Test("Static timestamp and expiry formatters avoid live ticking clocks and format compactly")
  func staticTimestampAndExpiryFormatting() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    #expect(AskCatbirdTimestampFormatting.relativeTimestamp(from: now.addingTimeInterval(-30), relativeTo: now) == "now")
    #expect(AskCatbirdTimestampFormatting.relativeTimestamp(from: now.addingTimeInterval(-5 * 60), relativeTo: now) == "5m")
    #expect(AskCatbirdTimestampFormatting.relativeTimestamp(from: now.addingTimeInterval(-3 * 3600), relativeTo: now) == "3h")
    #expect(AskCatbirdTimestampFormatting.relativeTimestamp(from: now.addingTimeInterval(-2 * 86_400), relativeTo: now) == "2d")

    #expect(AskCatbirdTimestampFormatting.expiryLabel(until: now.addingTimeInterval(30), relativeTo: now) == "Expires soon")
    #expect(AskCatbirdTimestampFormatting.expiryLabel(until: now.addingTimeInterval(20 * 60), relativeTo: now) == "Expires in 20m")
    #expect(AskCatbirdTimestampFormatting.expiryLabel(until: now.addingTimeInterval(24 * 3600), relativeTo: now) == "Expires in 24h")
    #expect(AskCatbirdTimestampFormatting.expiryLabel(until: now.addingTimeInterval(7 * 86_400), relativeTo: now) == "Expires in 7d")

    #expect(AskCatbirdTimestampFormatting.compactCount(42) == "42")
    #expect(AskCatbirdTimestampFormatting.compactCount(1_500) == "1.5K")
    #expect(AskCatbirdTimestampFormatting.compactCount(2_300_000) == "2.3M")
  }
}
