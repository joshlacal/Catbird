import Accelerate
import Foundation
import Petrel
import PetrelCatbird
import Testing

@testable import Catbird

@Suite("Two-Pillar Onboarding: Handle Probing, vDSP Lens, Zero-Tax Skip & Previous Setup")
struct OnboardingTwoPillarTests {

  // MARK: - 1. Handle Domain Probing & Ghost Suffix Classification

  @Test("Bare handles expand to .bsky.social and custom domains resolve PDS + key type")
  @MainActor
  func handleProberResolvesDefaultAndCustomPDS() async throws {
    let prober = LiveHandleDomainProber { request in
      let url = try #require(request.url)
      let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!

      if url.host() == "alice.sovereign.example" && url.path() == "/.well-known/atproto-did" {
        return (Data("did:plc:synthalicesov123".utf8), response)
      }
      if url.host() == "plc.directory" && url.path().contains("did:plc:synthalicesov123") {
        let doc = """
          {
            "id": "did:plc:synthalicesov123",
            "verificationMethod": [
              {
                "id": "did:plc:synthalicesov123#atproto",
                "type": "Multikey",
                "publicKeyMultibase": "zQ3shSyntheticSecp256k1Key"
              }
            ],
            "service": [
              {
                "id": "#atproto_pds",
                "type": "AtprotoPersonalDataServer",
                "serviceEndpoint": "https://pds.sovereign.example"
              }
            ]
          }
          """
        return (Data(doc.utf8), response)
      }
      throw URLError(.badURL)
    }

    let idle = await prober.probeHandle("   ")
    #expect(idle == .idle)

    let bare = await prober.probeHandle("alice")
    #expect(bare == .defaultBsky(inferredHandle: "alice.bsky.social"))

    let explicitBsky = await prober.probeHandle("@Alice.Bsky.Social")
    #expect(explicitBsky == .defaultBsky(inferredHandle: "alice.bsky.social"))

    let custom = await prober.probeHandle("alice.sovereign.example")
    #expect(
      custom
        == .verifiedCustomPDS(
          handle: "alice.sovereign.example",
          did: "did:plc:synthalicesov123",
          pdsEndpoint: URL(string: "https://pds.sovereign.example")!,
          signingKeyType: "ES256K"
        )
    )
  }

  @Test("DoH TXT parser extracts did= record and P-256 multibase key")
  func dohAndP256Parsing() throws {
    let dohJSON = """
      {
        "Status": 0,
        "Answer": [
          { "name": "_atproto.craft.example", "type": 16, "data": "\\"did=did:web:pds.craft.example\\"" }
        ]
      }
      """
    let parsedDID = LiveHandleDomainProber.parseDoHTXTRecord(from: Data(dohJSON.utf8))
    #expect(parsedDID == "did:web:pds.craft.example")

    let p256Doc = """
      {
        "id": "did:web:pds.craft.example",
        "verificationMethod": [
          { "id": "#atproto", "type": "Multikey", "publicKeyMultibase": "zDnaerSyntheticP256Key" }
        ],
        "service": [
          { "id": "#atproto_pds", "type": "AtprotoPersonalDataServer", "serviceEndpoint": "https://pds.craft.example" }
        ]
      }
      """
    let summary = try #require(LiveHandleDomainProber.parseDIDDocument(data: Data(p256Doc.utf8)))
    #expect(summary.pdsEndpoint.absoluteString == "https://pds.craft.example")
    #expect(summary.signingKeyType == "P-256")
  }

  // MARK: - 2. Hardware Accelerate.vDSP Cosine Affinity & <2ms Local Re-Ranking

  @Test("vDSP cosine affinity computes 8,463 256-d centroids accurately")
  func vdspCosineAffinityAcross8463Centroids() {
    let centroidCount = 8_463
    let dim = 256
    var userVector = [Float](repeating: 0, count: dim)
    userVector[0] = 3.0
    userVector[1] = 4.0  // norm = 5 -> normalized [0.6, 0.8, 0, ...]

    var centroidsFlat = [Float](repeating: 0, count: centroidCount * dim)
    // Centroid 0: aligned [0.6, 0.8, 0...] -> cosine = 1.0
    centroidsFlat[0] = 0.6
    centroidsFlat[1] = 0.8
    // Centroid 1: orthogonal [0, 0, 1.0, ...] -> cosine = 0.0
    centroidsFlat[dim + 2] = 1.0
    // Centroid 2: opposite [-0.6, -0.8, 0...] -> cosine = -1.0
    centroidsFlat[2 * dim + 0] = -0.6
    centroidsFlat[2 * dim + 1] = -0.8

    let scores = SceneOnboardingViewModel.computeOrbitAffinitiesVDSP(
      userVector: userVector,
      centroidsFlat: centroidsFlat,
      centroidCount: centroidCount
    )

    #expect(scores.count == centroidCount)
    #expect(abs(scores[0] - 1.0) < 1e-4)
    #expect(abs(scores[1] - 0.0) < 1e-4)
    #expect(abs(scores[2] - (-1.0)) < 1e-4)
  }

  @Test("Warm start offers previews without inferring choices or automatically requesting calibration")
  @MainActor
  func warmStartOrbitAndFastLocalRerank() async throws {
    let service = StubWarmIntelService()
    let vm = SceneOnboardingViewModel(service: service, mode: .newAccountOnboarding)

    await vm.prefetchWarmStartIfEligible(userDID: "did:plc:synthviewer1", followsCount: 42)
    #expect(vm.cohortBranch == .warmStart(existingFollowsCount: 42))
    #expect(vm.detectedOrbitClusters.isEmpty)
    #expect(vm.currentSelectionsPayload.isEmpty)
    #expect(vm.selectionWeights.isEmpty)
    #expect(vm.previewPosts.isEmpty)
    #expect(vm.displayedCommunities.map(\.communityId) == [101, 202])
    #expect(vm.heavyReposterDIDs.isEmpty)
    #expect(SceneOnboardingViewModel.maxTasteDuels == 3)

    // Calibration requires an explicit choice, even when follow seeds are available.
    await vm.loadCalibrationSwipes()
    #expect(vm.calibrationCards.isEmpty)
    vm.toggleCommunity(try #require(vm.displayedCommunities.first))
    await vm.loadCalibrationSwipes()
    #expect(vm.calibrationCards.count == 3)

    // Seed 20 synthetic preview posts across the two clusters
    let samplePosts: [HydratedSamplePost] = (0..<20).map { idx in
      let isNoisyCluster = idx % 2 == 0
      return HydratedSamplePost(
        uri: "at://did:plc:synthpost\(idx)/app.bsky.feed.post/3l\(idx)",
        authorDID: isNoisyCluster ? "did:plc:synthnoisyreposter" : "did:plc:synthmaker\(idx)",
        authorHandle: "voice\(idx).bsky.social",
        authorDisplayName: "Voice \(idx)",
        text: "Sample post \(idx)",
        likeCount: isNoisyCluster ? 4 : 40,
        replyCount: isNoisyCluster ? 30 : 2,
        communityId: isNoisyCluster ? 202 : 101,
        communityTitle: isNoisyCluster ? "Cable News & Dunks" : "Swift & Apple Craft",
        authorRole: isNoisyCluster ? .conversationalist : .visualMaker
      )
    }
    vm.seedPreviewPostsForLocalRerank(samplePosts, estimatedDaily: 60)
    // 10 distinct visual makers + 2 capped posts from noisy reposter (perAuthorCap = 2 for Balanced)
    #expect(vm.previewPosts.count == 12)
    // An unknown cluster cannot mutate the preview or impose a hide.
    vm.setOrbitDisposition(.quiet, for: "202")
    #expect(vm.previewPosts.contains { $0.communityId == 202 })
    #expect(vm.lastVDSPRerankDurationMs < 10.0)
  }

  // MARK: - 3. Zero-Tax Skip & Editorial Calm Starter Feed Routing

  @Test("Cold-start Zero-Tax Skip routes to EditorialCalmFeedGenerator and enables resumable pill")
  @MainActor
  func coldStartZeroTaxSkipRoutesToEditorialCalmFeed() throws {
    let suiteName = "test.onboarding.skip.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let userDID = "did:plc:synthcoldskipper"
    let manager = OnboardingManager(accountDID: userDID, userDefaults: defaults)

    var routedDID: String?
    let token = NotificationCenter.default.addObserver(
      forName: .onboardingRouteToEditorialCalmFeed,
      object: nil,
      queue: nil
    ) { note in
      routedDID = note.object as? String
    }
    defer { NotificationCenter.default.removeObserver(token) }

    manager.skipToTimelineImmediately(
      for: userDID,
      cohort: .coldStart(cameFromStarterPack: false),
      skippedAtStep: "spatialPrimer"
    )

    #expect(manager.hasCompletedWelcome(for: userDID))
    #expect(!manager.showWelcomeSheet)
    #expect(manager.showResumableLensPill)
    #expect(routedDID == userDID)
  }

  // MARK: - 4. Compatibility with earlier setup records

  @Test("A previous follow batch preserves muted reposts and the original retry record across relaunch")
  @MainActor
  func previousSetupPreservesMutedReposts() throws {
    let suiteName = "test.onboarding.upgrade.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let viewer = "did:plc:legacy"
    let oldKey = "onboarding.\(viewer).onboarding.pendingCommitRetry"
    let batch = (0..<63).map { "did:plc:prior\($0)" }
    let old = try JSONEncoder().encode(["failedFollowDIDs": batch, "failedPinnedFeedURIs": []])
    defaults.set(old, forKey: oldKey)
    defaults.set([batch[0], batch[1]], forKey: "MutedRepostAuthorDIDs.\(viewer)")
    let manager = OnboardingManager(accountDID: viewer, userDefaults: defaults)
    let notice = try #require(manager.previousSetupNotice)
    manager.dismissPreviousSetupNotice(notice)
    #expect(manager.previousSetupNotice == nil)
    manager.configure(accountDID: viewer)
    #expect(manager.previousSetupNotice == nil)

    let relaunched = OnboardingManager(accountDID: viewer, userDefaults: defaults)
    #expect(relaunched.previousSetupNotice == notice)
    #expect(defaults.data(forKey: oldKey) == old)
    let settings = FeedFilterSettings(accountDID: viewer, defaults: defaults)
    #expect(settings.isRepostMuted(for: batch[0]))
    #expect(settings.isRepostMuted(for: batch[1]))
    #expect(!settings.isRepostMuted(for: batch[2]))
  }

  @Test("An existing follow lookup only seeds suggestions and never changes filters")
  @MainActor
  func warmStartUsesExistingSeeds() async {
    let model = SceneOnboardingViewModel(service: StubWarmIntelService(), mode: .newAccountOnboarding)
    let seeds = (1...12).map { "did:plc:test\($0)" }
    let temperature = model.selectedTemperature
    let originalsOnly = model.originalsOnlyForHeavyReposters

    await model.prefetchWarmStartIfEligible(userDID: "did:plc:viewer", followsCount: seeds.count, seeds: seeds)

    #expect(model.seedFollowDIDs == seeds)
    #expect(model.selectedTemperature == temperature)
    #expect(model.originalsOnlyForHeavyReposters == originalsOnly)
    #expect(model.currentSelectionsPayload.isEmpty)
  }

  @Test("Existing quiet and warm discourse filters still work after upgrading")
  @MainActor
  func smartFilterLegacyNormalizationAndDiscourseMapping() throws {
    let suiteName = "test.onboarding.smartfilter.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let userDID = "did:plc:synthfilterviewer"
    let (legacyRule, warmRule) = Self.savedSetupRules(for: userDID)
    let encodedLegacy = try JSONEncoder().encode([legacyRule, warmRule])
    let key = "smartFilters.v1.\(userDID)"
    defaults.set(encodedLegacy, forKey: key)
    let manager = OnboardingManager(accountDID: userDID, userDefaults: defaults)
    let store = SmartFilterRuleStore(defaults: defaults)
    let normalized = store.compiledRules(for: userDID)
    #expect(normalized.homeWideRules.count == 2)
    #expect(normalized.homeWideRules.allSatisfy { $0.targetActorDID == userDID })
    #expect(defaults.data(forKey: key) == encodedLegacy)
    #expect(manager.previousSetupNotice == nil)

    let candidate = FeedFilterCandidate(
      cid: "bafysynthpost",
      authorDID: "did:plc:synthother",
      repostActorDID: nil,
      kind: .original,
      text: "Hostile post",
      authoredAltText: []
    )
    let hiddenDecision = FeedRuleEngine.evaluate(
      candidate,
      rules: normalized.homeWideRules,
      semanticFeatures: PostSemanticFeatures(topics: ["Cable News & Dunks"])
    )
    #expect(hiddenDecision == .hidden(ruleID: legacyRule.id))

    #expect(
      FeedRuleEngine.evaluate(
        candidate,
        rules: normalized.homeWideRules,
        semanticFeatures: PostSemanticFeatures(behaviors: [.personalInsult])
      ) == .collapsed(ruleID: warmRule.id)
    )

    // A previously unfiltered account must stay unfiltered.
    manager.configure(accountDID: "did:plc:untouched")
    #expect(store.compiledRules(for: "did:plc:untouched").homeWideRules.isEmpty)
    #expect(defaults.data(forKey: key) == encodedLegacy)
  }

  @Test("Account switches and late dismissals never expose or erase another viewer’s prior setup")
  @MainActor
  func previousSetupIsViewerScoped() throws {
    let suite = "test.onboarding.switch.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let first = "did:plc:first"
    let second = "did:plc:second"
    let key = "onboarding.\(first).onboarding.pendingCommitRetry"
    let otherKey = "onboarding.\(second).onboarding.pendingCommitRetry"
    let follows = Data(#"{"failedFollowDIDs":["did:plc:prior"],"failedPinnedFeedURIs":[]}"#.utf8)
    let pins = Data(
      #"{"failedFollowDIDs":[],"failedPinnedFeedURIs":["at://did:plc:maker/app.bsky.feed.generator/one"]}"#.utf8)
    defaults.set(follows, forKey: key)
    defaults.set(pins, forKey: otherKey)
    defaults.set(follows, forKey: "onboarding.pendingCommitRetry")
    let manager = OnboardingManager(userDefaults: defaults)
    #expect(manager.previousSetupNotice == nil)
    manager.configure(accountDID: first)
    let previous = try #require(manager.previousSetupNotice)
    manager.configure(accountDID: second)
    manager.dismissPreviousSetupNotice(previous)
    #expect(manager.previousSetupNotice?.accountDID == second)
    manager.dismissPreviousSetupNotice(try #require(manager.previousSetupNotice))
    manager.configure(accountDID: first)
    #expect(manager.previousSetupNotice == previous)
    manager.configure(accountDID: second)
    #expect(manager.previousSetupNotice == nil)
    #expect(defaults.data(forKey: key) == follows)
    #expect(defaults.data(forKey: otherKey) == pins)
  }

  @Test(
    "Empty, partial or unreadable old records survive without offering an action",
    arguments: [
      #"{"failedFollowDIDs":[],"failedPinnedFeedURIs":[]}"#, #"{"failedFollowDIDs":["did:plc:prior"]}"#,
      "not JSON"
    ])
  @MainActor
  func unreadablePreviousSetup(payload: String) throws {
    let suite = "test.onboarding.corrupt.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let key = "onboarding.did:plc:viewer.onboarding.pendingCommitRetry"
    let bytes = Data(payload.utf8)
    defaults.set(bytes, forKey: key)
    let manager = OnboardingManager(accountDID: "did:plc:viewer", userDefaults: defaults)
    #expect(manager.previousSetupNotice == nil)
    #expect(defaults.data(forKey: key) == bytes)
  }

  @Test("Opening a fresh setup keeps the existing Welcome draft and starts with no choices")
  @MainActor
  func priorAttemptOpensEmptyExplorer() async throws {
    let suite = "test.onboarding.explorer.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let viewer = "did:plc:viewer"
    let key = "onboarding.\(viewer).onboarding.pendingCommitRetry"
    let bytes = Data(#"{"failedFollowDIDs":["did:plc:prior"],"failedPinnedFeedURIs":["malformed"]}"#.utf8)
    defaults.set(bytes, forKey: key)
    let manager = OnboardingManager(accountDID: viewer, userDefaults: defaults)
    let service = OnboardingIntelligenceTests.MockIntelligenceService()
    let original = SceneOnboardingViewModel(service: service)
    await original.loadInitialCatalog()
    original.toggleCommunity(try #require(original.featuredCommunities.first))
    let draft = original.exportExplorerSnapshot()
    manager.saveExplorerSnapshot(draft, for: viewer)
    let model = SceneOnboardingViewModel(service: service, mode: .tuneExistingFeed)
    await model.startEntry(.explorer)
    #expect(model.currentBeat == .explorer)
    #expect(!model.canAdvanceFromExplorer)
    #expect(model.pinnedDIDs.isEmpty && model.selectedFeedURIs.isEmpty)
    #expect(service.lastSolveInput == nil)
    #expect(service.writes == 0)
    #expect(manager.savedExplorerSnapshot(for: viewer) == draft)
    #expect(defaults.data(forKey: key) == bytes)
  }

  // MARK: - 5. Post-3rd-Message Labyrinth Backup JIT Trigger

  @Test("Labyrinth JIT banner stays dormant under 3 messages and activates at >= 3 until configured")
  func labyrinthPostThirdMessageJITGate() throws {
    let suiteName = "test.labyrinth.jit.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let userDID = "did:plc:synthchatters"
    #expect(
      !LabyrinthBackupJITCoordinator.shouldShowJITBanner(encryptedMessageCount: 0, userDID: userDID, defaults: defaults)
    )
    #expect(
      !LabyrinthBackupJITCoordinator.shouldShowJITBanner(encryptedMessageCount: 2, userDID: userDID, defaults: defaults)
    )
    #expect(
      LabyrinthBackupJITCoordinator.shouldShowJITBanner(encryptedMessageCount: 3, userDID: userDID, defaults: defaults))

    LabyrinthBackupJITCoordinator.markConfigured(true, for: userDID, defaults: defaults)
    #expect(
      !LabyrinthBackupJITCoordinator.shouldShowJITBanner(encryptedMessageCount: 5, userDID: userDID, defaults: defaults)
    )
  }
}

extension OnboardingTwoPillarTests {
  private static func savedSetupRules(for userDID: String) -> (FeedFilterRule, FeedFilterRule) {
    let legacyRule = FeedFilterRule(
      accountDID: userDID,
      rawText: "Onboarding Quiet: Cable News & Dunks [202]",
      targetActorDID: FeedFilterRule.legacyEveryoneTarget,
      actorRoles: [.contentAuthor, .repostActor],
      postKinds: Set(FeedFilterPostKind.allCases),
      semanticGroups: [SemanticPredicateGroup(alternatives: [.topic("cable news & dunks")])],
      action: .hide
    )
    let warmRule = FeedFilterRule(
      accountDID: userDID, rawText: "Onboarding Discourse: Warm — Skip Provocation",
      targetActorDID: userDID, actorRoles: [.contentAuthor, .repostActor],
      postKinds: Set(FeedFilterPostKind.allCases),
      semanticGroups: [SemanticPredicateGroup(alternatives: [.behavior(.hostility), .behavior(.personalInsult)])],
      action: .collapse
    )
    return (legacyRule, warmRule)
  }

  @Test("Explicit feed pins keep unique valid feeds in order with one persist and invalidation")
  @MainActor
  func batchPinsValidUniqueFeedsInOrder() async throws {
    let userDID = "did:plc:synthpinbatch"
    let preferences = Preferences(accountDID: userDID)
    preferences.pinnedFeeds = ["following"]

    var (readCount, persistCount, invalidateCount) = (0, 0, 0)
    let actions = FeedLibraryActions(
      accountDID: userDID,
      read: {
        readCount += 1
        return preferences
      },
      persist: { _ in
        persistCount += 1
        return .synced
      },
      invalidate: { invalidateCount += 1 }
    )

    let feedAlpha = "at://did:plc:synthfeed/app.bsky.feed.generator/alpha"
    let feedBeta = "at://did:plc:synthfeed/app.bsky.feed.generator/beta"
    let feedGamma = "at://did:plc:synthfeed/app.bsky.feed.generator/gamma"
    let requested = [feedAlpha, "not-a-valid-uri", feedBeta, feedAlpha, feedGamma]
    let parsed = requested.compactMap { try? ATProtocolURI(uriString: $0) }
    let count = try await actions.add(parsed, to: .pinned)
    #expect(count == 3)

    #expect(readCount == 1)
    #expect(persistCount == 1)
    #expect(invalidateCount == 1)
    #expect(preferences.pinnedFeeds == ["following", feedAlpha, feedBeta, feedGamma])
    #expect(actions.pinnedFeeds == ["following", feedAlpha, feedBeta, feedGamma])
  }

  @Test("Empty and malformed inputs never persist or invalidate pinned feeds")
  @MainActor
  func skipsPinningForEmptyOrMalformedURIs() async throws {
    let userDID = "did:plc:synthpinskip"
    let preferences = Preferences(accountDID: userDID)
    preferences.pinnedFeeds = ["following"]

    var (readCount, persistCount, invalidateCount) = (0, 0, 0)
    let actions = FeedLibraryActions(
      accountDID: userDID,
      read: {
        readCount += 1
        return preferences
      },
      persist: { _ in
        persistCount += 1
        return .synced
      },
      invalidate: { invalidateCount += 1 }
    )

    for pinnedFeedURIs in [[], ["", "not-a-valid-uri", "https://example.com/feed"]] {
      let parsed = pinnedFeedURIs.compactMap { try? ATProtocolURI(uriString: $0) }
      let count = try await actions.add(parsed, to: .pinned)
      #expect(count == 0)
    }

    #expect(readCount == 0)
    #expect(persistCount == 0)
    #expect(invalidateCount == 0)
    #expect(preferences.pinnedFeeds == ["following"])
    #expect(actions.pinnedFeeds.isEmpty)
  }

  @Test("Old follows and pins do not become selections or writes even when the same items are offered")
  @MainActor
  func earlierAttemptsNeverAuthorizeFreshWrites() async throws {
    let suite = "test.onboarding.review.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let viewer = "did:plc:onboardingreview"
    let did = "did:plc:prior"
    let uri = "at://did:plc:maker/app.bsky.feed.generator/one"
    let key = "onboarding.\(viewer).onboarding.pendingCommitRetry"
    let bytes = try JSONEncoder().encode(["failedFollowDIDs": [did], "failedPinnedFeedURIs": [uri, uri]])
    defaults.set(bytes, forKey: key)
    let manager = OnboardingManager(accountDID: viewer, userDefaults: defaults)
    #expect(manager.previousSetupNotice != nil)
    var writes: [CommunityReviewTarget] = []
    let dependencies = CommunityReviewDependencies(
      accountDID: viewer, isCurrent: { true },
      inspect: { targets, _ in targets.reduce(into: [:]) { $0[$1] = .ready } },
      submit: { target, _ in
        writes.append(target)
        return .confirmed
      },
      receipts: CommunityReviewReceiptStore(defaults: defaults))
    let session = CommunityReviewSession(
      accountDID: viewer, catalogVersion: "current",
      people: [.init(did: did, handle: "prior.example", displayName: "Prior", bio: "")],
      feeds: [
        .init(uri: uri, displayName: "Feed", creatorHandle: "maker.example", description: "", communityTitle: "")
      ],
      dependencies: dependencies)
    await session.load()
    await session.resume()
    await session.preview()
    #expect(session.prepared && session.selection.isEmpty)
    #expect(session.review == nil && session.unfinished == nil)
    #expect(writes.isEmpty)
    session.toggle(.pin(uri))
    await session.preview()
    let draft = try #require(session.review)
    #expect(draft.people.isEmpty)
    #expect(writes.isEmpty)
    await session.apply(draft)
    #expect(writes == [.pin(uri)])
    #expect(defaults.data(forKey: key) == bytes)
  }

  @Test("Dismissing an old notice keeps a newer unresolved review separate and unchanged")
  @MainActor
  func legacyNoticeLeavesCurrentReceiptUntouched() throws {
    let suite = "test.onboarding.receipts.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let viewer = "did:plc:viewer"
    let legacyKey = "onboarding.\(viewer).onboarding.pendingCommitRetry"
    let bytes = Data(#"{"failedFollowDIDs":["did:plc:prior"],"failedPinnedFeedURIs":[]}"#.utf8)
    defaults.set(bytes, forKey: legacyKey)
    let store = CommunityReviewReceiptStore(defaults: defaults)
    let target = CommunityReviewTarget.follow("did:plc:new")
    let receipt = CommunityReviewReceipt(
      id: UUID(), createdAt: Date(), catalogVersion: "current",
      entries: [.init(target: target, sourceID: 497, submitted: true, status: .checking)])
    store.update(receipt, accountDID: viewer)
    let manager = OnboardingManager(accountDID: viewer, userDefaults: defaults)
    manager.dismissPreviousSetupNotice(try #require(manager.previousSetupNotice))
    let latest = store.latest(
      accountDID: viewer, catalogVersion: "current", offered: [target], sourceID: { _ in 497 })
    #expect(latest?.id == receipt.id)
    #expect(latest?.entries.first?.status == .checking)
    #expect(defaults.data(forKey: legacyKey) == bytes)
  }

  @Test("A failed feed batch rolls back pins without creating a legacy setup action")
  @MainActor
  func batchPinFailureLeavesNoLegacyRetry() async throws {
    let suiteName = "test.onboarding.pinbatchfail.\(UUID().uuidString)"
    let isolatedDefaults = try #require(UserDefaults(suiteName: suiteName))
    defer { isolatedDefaults.removePersistentDomain(forName: suiteName) }

    let userDID = "did:plc:synthpinbatchfail"
    let manager = OnboardingManager(accountDID: userDID, userDefaults: isolatedDefaults)
    let preferences = Preferences(accountDID: userDID)
    preferences.pinnedFeeds = ["following"]

    var (readCount, persistCount) = (0, 0)
    let actions = FeedLibraryActions(
      accountDID: userDID,
      read: {
        readCount += 1
        return preferences
      },
      persist: { _ in
        persistCount += 1
        throw URLError(.notConnectedToInternet)
      },
      invalidate: {}
    )

    let feedAlpha = "at://did:plc:synthfeed/app.bsky.feed.generator/alpha"
    let feedBeta = "at://did:plc:synthfeed/app.bsky.feed.generator/beta"
    let requested = [feedAlpha, "not-a-valid-uri", feedBeta, feedAlpha, ""]
    let parsed = requested.compactMap { try? ATProtocolURI(uriString: $0) }
    await #expect(throws: URLError.self) { try await actions.add(parsed, to: .pinned) }

    #expect(readCount == 1)
    #expect(persistCount == 1)
    #expect(preferences.pinnedFeeds == ["following"])
    #expect(actions.pinnedFeeds == ["following"])
    manager.configure(accountDID: userDID)
    #expect(manager.previousSetupNotice == nil)
    #expect(isolatedDefaults.data(forKey: "onboarding.\(userDID).onboarding.pendingCommitRetry") == nil)
  }
}
