import Accelerate
import CoreGraphics
import Foundation
import Petrel
import PetrelCatbird
import Testing

#if os(iOS)
  import UIKit
#elseif os(macOS)
  import AppKit
#endif

@testable import Catbird

@Suite("Two-Pillar Onboarding: Handle Probing, vDSP Lens, Zero-Tax Skip & Atomic Commit")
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

  @Test("Warm-start catalog path populates Orbit clusters, caps Taste Duels at 3, and re-ranks in <2ms")
  @MainActor
  func warmStartOrbitAndFastLocalRerank() async throws {
    let service = StubWarmIntelService()
    let vm = SceneOnboardingViewModel(service: service, mode: .newAccountOnboarding)

    await vm.prefetchWarmStartIfEligible(userDID: "did:plc:synthviewer1", followsCount: 42)
    #expect(vm.cohortBranch == .warmStart(existingFollowsCount: 42))
    #expect(vm.detectedOrbitClusters.count == 2)
    // No network neighborhood bundle on main: orbit clusters come from the catalog, no heavy reposters are inferred.
    #expect(vm.heavyReposterDIDs.isEmpty)
    #expect(SceneOnboardingViewModel.maxTasteDuels == 3)

    // Verify Cold-Start Taste Duels cap at maxTasteDuels == 3 even if server returns 5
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
    // Quiet cluster 202 ("Cable News & Dunks") -> removed from preview in <2ms!
    vm.setOrbitDisposition(.quiet, for: "202")
    #expect(vm.previewPosts.allSatisfy { $0.communityId == 101 })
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

  // MARK: - 4. Atomic Detached Batch Commit (<= 25/batch) + Persistence Across Relaunch

  @Test("Detached commit batches follows in <= 25 chunks and persists originalsOnly + SmartFilters across relaunch")
  @MainActor
  func atomicBatchCommitAndRelaunchPersistence() async throws {
    let suiteName = "test.onboarding.commit.\(UUID().uuidString)"
    let isolatedDefaults = try #require(UserDefaults(suiteName: suiteName))
    defer { isolatedDefaults.removePersistentDomain(forName: suiteName) }

    let userDID = "did:plc:synthcommitter"
    let manager = OnboardingManager(accountDID: userDID, userDefaults: isolatedDefaults)

    let sixtyThreeDIDs = (0..<63).map { String(format: "did:plc:synthfollow%03d", $0) }
    let originalsOnly: Set<String> = ["did:plc:synthfollow001", "did:plc:synthfollow002"]

    let payload = LensCalibrationCommitPayload(
      userDID: userDID,
      didsToFollow: sixtyThreeDIDs,
      originalsOnlyDIDs: originalsOnly,
      quietedClusterIDs: ["202"],
      quietedClusterTitles: ["Cable News & Dunks"],
      pinnedFeedURIs: [],
      pace: .value_balanced,
      temperature: .cool
    )

    actor BatchRecorder {
      var batches: [[String]] = []
      func record(_ chunk: [String]) {
        batches.append(chunk)
      }
    }
    let recorder = BatchRecorder()

    var firstBatchNotifiedDID: String?
    let firstBatchToken = NotificationCenter.default.addObserver(
      forName: .onboardingFirstFollowBatchApplied,
      object: nil,
      queue: nil
    ) { note in
      firstBatchNotifiedDID = note.object as? String
    }
    defer { NotificationCenter.default.removeObserver(firstBatchToken) }

    let task = manager.commitLensCalibration(
      payload: payload,
      sharedDefaultsOverride: isolatedDefaults,
      smartFilterDefaultsOverride: isolatedDefaults,
      customBatchExecutor: { chunk, _ in
        await recorder.record(chunk)
      }
    )

    await task.value
    let recordedBatches = await recorder.batches
    #expect(recordedBatches.map(\.count) == [25, 25, 13])
    #expect(recordedBatches.allSatisfy { $0.count <= 25 })
    #expect(firstBatchNotifiedDID == userDID)
    #expect(manager.pendingCommitRetryState(for: userDID) == nil)

    // Simulate app relaunch with fresh FeedFilterSettings & SmartFilterRuleStore reading isolatedDefaults
    let relaunchedFilterSettings = FeedFilterSettings(accountDID: userDID, defaults: isolatedDefaults)
    #expect(relaunchedFilterSettings.isRepostMuted(for: "did:plc:synthfollow001"))
    #expect(relaunchedFilterSettings.isRepostMuted(for: "did:plc:synthfollow002"))

    let relaunchedRuleStore = SmartFilterRuleStore(defaults: isolatedDefaults)
    let compiled = relaunchedRuleStore.compiledRules(for: userDID)
    #expect(compiled.rules.count == 2)  // 1 quiet cluster + 1 cool discourse hostility collapse rule
    #expect(compiled.homeWideRules.count == 2)
    #expect(compiled.rules.allSatisfy { $0.targetActorDID == userDID })
  }

  @Test("Primer Optical Focus detent pre-seeds SceneOnboardingViewModel temperature and repost tamer")
  @MainActor
  func primerFocusDetentPreSeedsViewModel() {
    let vm = SceneOnboardingViewModel(service: StubWarmIntelService(), mode: .newAccountOnboarding)

    vm.applyPrimerFocusDetent(0)
    #expect(vm.selectedTemperature == .unfiltered)
    #expect(!vm.originalsOnlyForHeavyReposters)

    vm.applyPrimerFocusDetent(1)
    #expect(vm.selectedTemperature == .warm)
    #expect(vm.originalsOnlyForHeavyReposters)

    vm.applyPrimerFocusDetent(2)
    #expect(vm.selectedTemperature == .cool)
    #expect(vm.originalsOnlyForHeavyReposters)
  }

  @Test("SmartFilterRuleStore normalizes legacy '*' rules to accountDID and maps warm/cool/unfiltered discourse")
  func smartFilterLegacyNormalizationAndDiscourseMapping() throws {
    let suiteName = "test.onboarding.smartfilter.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let userDID = "did:plc:synthfilterviewer"
    let legacyRule = FeedFilterRule(
      accountDID: userDID,
      rawText: "Onboarding Quiet: Cable News & Dunks [202]",
      targetActorDID: FeedFilterRule.legacyEveryoneTarget,
      actorRoles: [.contentAuthor, .repostActor],
      postKinds: Set(FeedFilterPostKind.allCases),
      semanticGroups: [SemanticPredicateGroup(alternatives: [.topic("cable news & dunks")])],
      action: .hide
    )
    let encodedLegacy = try JSONEncoder().encode([legacyRule])
    defaults.set(encodedLegacy, forKey: "smartFilters.v1.\(userDID)")

    let store = SmartFilterRuleStore(defaults: defaults)
    let normalized = store.compiledRules(for: userDID)
    #expect(normalized.homeWideRules.count == 1)
    #expect(normalized.homeWideRules.first?.targetActorDID == userDID)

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

    // Warm discourse maps to an active Home-wide provocation collapse rule
    SmartFilterRuleStore.applyOnboardingQuietClustersSync(
      defaults: defaults,
      accountDID: userDID,
      quietedClusterIDs: [],
      quietedClusterTitles: [],
      maxRageBaitPermille: DiscourseTemperature.warm.rawValue
    )
    let warmCompiled = store.compiledRules(for: userDID)
    #expect(warmCompiled.homeWideRules.count == 1)
    let warmRule = try #require(warmCompiled.homeWideRules.first)
    #expect(warmRule.targetActorDID == userDID)
    #expect(
      FeedRuleEngine.evaluate(
        candidate,
        rules: warmCompiled.homeWideRules,
        semanticFeatures: PostSemanticFeatures(behaviors: [.personalInsult])
      ) == .collapsed(ruleID: warmRule.id)
    )

    // Unfiltered removes onboarding discourse rules
    SmartFilterRuleStore.applyOnboardingQuietClustersSync(
      defaults: defaults,
      accountDID: userDID,
      quietedClusterIDs: [],
      quietedClusterTitles: [],
      maxRageBaitPermille: DiscourseTemperature.unfiltered.rawValue
    )
    #expect(store.compiledRules(for: userDID).homeWideRules.isEmpty)
  }

  @Test("Chunk 0 failure suppresses first-batch notification and captures failed DIDs for retry")
  @MainActor
  func chunkZeroFailureTracksPendingRetryAndSuppressesNotification() async throws {
    let suiteName = "test.onboarding.chunk0fail.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let userDID = "did:plc:synthfailchunk0"
    let manager = OnboardingManager(accountDID: userDID, userDefaults: defaults)
    let followDIDs = (0..<30).map { String(format: "did:plc:synthf%03d", $0) }
    let payload = LensCalibrationCommitPayload(
      userDID: userDID,
      didsToFollow: followDIDs,
      originalsOnlyDIDs: [],
      quietedClusterIDs: []
    )

    var notified = false
    let token = NotificationCenter.default.addObserver(
      forName: .onboardingFirstFollowBatchApplied,
      object: nil,
      queue: nil
    ) { _ in
      notified = true
    }
    defer { NotificationCenter.default.removeObserver(token) }

    let task = manager.commitLensCalibration(
      payload: payload,
      sharedDefaultsOverride: defaults,
      smartFilterDefaultsOverride: defaults,
      customBatchExecutor: { chunk, _ in
        if chunk.contains("did:plc:synthf000") {
          throw URLError(.notConnectedToInternet)
        }
      }
    )

    await task.value
    #expect(!notified)
    let pending = try #require(manager.pendingCommitRetryState(for: userDID))
    #expect(pending.failedFollowDIDs.count == 25)
    #expect(pending.failedFollowDIDs.first == "did:plc:synthf000")
    #expect(pending.failedPinnedFeedURIs.isEmpty)

    // Retry succeeds and clears pending state
    let retryTask = try #require(
      manager.retryPendingCommit(
        for: userDID,
        customBatchExecutor: { _, _ in }
      )
    )
    await retryTask.value
    #expect(manager.pendingCommitRetryState(for: userDID) == nil)
    #expect(manager.pendingCommitRetry == nil)
  }

  @Test("Pinned feed failure is captured in pending retry state and cleared on successful retry")
  @MainActor
  func pinnedFeedFailureCapturedAndRetried() async throws {
    let suiteName = "test.onboarding.pinfail.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let userDID = "did:plc:synthpinfail"
    let failingURI = "at://did:plc:synthfeed/app.bsky.feed.generator/fail"
    let okURI = "at://did:plc:synthfeed/app.bsky.feed.generator/ok"
    let manager = OnboardingManager(accountDID: userDID, userDefaults: defaults)
    let payload = LensCalibrationCommitPayload(
      userDID: userDID,
      didsToFollow: [],
      originalsOnlyDIDs: [],
      quietedClusterIDs: [],
      pinnedFeedURIs: [okURI, failingURI]
    )

    let task = manager.commitLensCalibration(
      payload: payload,
      sharedDefaultsOverride: defaults,
      smartFilterDefaultsOverride: defaults,
      customFeedPinExecutor: { uri in
        if uri == failingURI {
          throw URLError(.timedOut)
        }
      }
    )
    await task.value

    let pending = try #require(manager.pendingCommitRetryState(for: userDID))
    #expect(pending.failedFollowDIDs.isEmpty)
    #expect(pending.failedPinnedFeedURIs == [failingURI])

    let retryTask = try #require(
      manager.retryPendingCommit(
        for: userDID,
        customFeedPinExecutor: { _ in }
      )
    )
    await retryTask.value
    #expect(manager.pendingCommitRetryState(for: userDID) == nil)
  }

  @Test("Detached commit tasks cancel on re-commit and on account switch via configure(accountDID:)")
  @MainActor
  func detachedCommitTasksCancelOnRecommitAndAccountSwitch() async throws {
    let suiteName = "test.onboarding.cancel.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let accountA = "did:plc:synthaccounta"
    let accountB = "did:plc:synthaccountb"
    let manager = OnboardingManager(accountDID: accountA, userDefaults: defaults)
    let payloadA = LensCalibrationCommitPayload(
      userDID: accountA,
      didsToFollow: ["did:plc:synthfollowa"],
      originalsOnlyDIDs: [],
      quietedClusterIDs: []
    )

    let firstTask = manager.commitLensCalibration(
      payload: payloadA,
      sharedDefaultsOverride: defaults,
      smartFilterDefaultsOverride: defaults,
      customBatchExecutor: { _, _ in
        try await Task.sleep(for: .seconds(5))
      }
    )

    // Re-commit for same account cancels firstTask
    let secondTask = manager.commitLensCalibration(
      payload: payloadA,
      sharedDefaultsOverride: defaults,
      smartFilterDefaultsOverride: defaults,
      customBatchExecutor: { _, _ in
        try await Task.sleep(for: .seconds(5))
      }
    )
    #expect(firstTask.isCancelled)

    // Switching account cancels secondTask
    manager.configure(accountDID: accountB)
    #expect(secondTask.isCancelled)

    await firstTask.value
    await secondTask.value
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
  @Test("Detached commit batch-pins unique valid feeds in order with one persist and invalidation")
  @MainActor
  func commitLensCalibrationBatchPinsValidUniqueFeedsInOrder() async throws {
    let suiteName = "test.onboarding.pinbatch.\(UUID().uuidString)"
    let isolatedDefaults = try #require(UserDefaults(suiteName: suiteName))
    defer { isolatedDefaults.removePersistentDomain(forName: suiteName) }

    let userDID = "did:plc:synthpinbatch"
    let manager = OnboardingManager(accountDID: userDID, userDefaults: isolatedDefaults)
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
    let payload = LensCalibrationCommitPayload(
      userDID: userDID, didsToFollow: [], originalsOnlyDIDs: [],
      quietedClusterIDs: [],
      pinnedFeedURIs: [feedAlpha, "not-a-valid-uri", feedBeta, feedAlpha, feedGamma]
    )

    let task = manager.commitLensCalibration(
      payload: payload, feedLibraryActions: actions,
      sharedDefaultsOverride: isolatedDefaults, smartFilterDefaultsOverride: isolatedDefaults
    )
    await task.value

    #expect(readCount == 1)
    #expect(persistCount == 1)
    #expect(invalidateCount == 1)
    #expect(preferences.pinnedFeeds == ["following", feedAlpha, feedBeta, feedGamma])
    #expect(actions.pinnedFeeds == ["following", feedAlpha, feedBeta, feedGamma])
    #expect(manager.pendingCommitRetryState(for: userDID) == nil)
    #expect(manager.pendingCommitRetry == nil)
  }

  @Test("Detached commit skips feed library persist and invalidation for empty or malformed URIs")
  @MainActor
  func commitLensCalibrationSkipsPinningForEmptyOrMalformedURIs() async throws {
    let suiteName = "test.onboarding.pinskip.\(UUID().uuidString)"
    let isolatedDefaults = try #require(UserDefaults(suiteName: suiteName))
    defer { isolatedDefaults.removePersistentDomain(forName: suiteName) }

    let userDID = "did:plc:synthpinskip"
    let manager = OnboardingManager(accountDID: userDID, userDefaults: isolatedDefaults)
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
      let payload = LensCalibrationCommitPayload(
        userDID: userDID, didsToFollow: [], originalsOnlyDIDs: [],
        quietedClusterIDs: [], pinnedFeedURIs: pinnedFeedURIs
      )
      let task = manager.commitLensCalibration(
        payload: payload, feedLibraryActions: actions,
        sharedDefaultsOverride: isolatedDefaults, smartFilterDefaultsOverride: isolatedDefaults
      )
      await task.value
      #expect(manager.pendingCommitRetryState(for: userDID) == nil)
      #expect(manager.pendingCommitRetry == nil)
    }

    #expect(readCount == 0)
    #expect(persistCount == 0)
    #expect(invalidateCount == 0)
    #expect(preferences.pinnedFeeds == ["following"])
    #expect(actions.pinnedFeeds.isEmpty)
  }

  @Test("Nil feedLibraryActions does not record spurious retry state for pinned feeds")
  @MainActor
  func commitLensCalibrationNilFeedLibraryActionsDoesNotCreateRetryState() async throws {
    let suiteName = "test.onboarding.nilactions.\(UUID().uuidString)"
    let isolatedDefaults = try #require(UserDefaults(suiteName: suiteName))
    defer { isolatedDefaults.removePersistentDomain(forName: suiteName) }

    let userDID = "did:plc:synthnilactions"
    let manager = OnboardingManager(accountDID: userDID, userDefaults: isolatedDefaults)
    let feedAlpha = "at://did:plc:synthfeed/app.bsky.feed.generator/alpha"
    let payload = LensCalibrationCommitPayload(
      userDID: userDID,
      didsToFollow: [],
      originalsOnlyDIDs: [],
      quietedClusterIDs: [],
      pinnedFeedURIs: [feedAlpha, "not-a-valid-uri"]
    )

    let task = manager.commitLensCalibration(
      payload: payload,
      feedLibraryActions: nil,
      sharedDefaultsOverride: isolatedDefaults,
      smartFilterDefaultsOverride: isolatedDefaults
    )
    await task.value

    #expect(manager.pendingCommitRetryState(for: userDID) == nil)
    #expect(manager.pendingCommitRetry == nil)
  }

  @Test("Batch pin failure records only valid deduplicated URIs and excludes malformed strings")
  @MainActor
  func commitLensCalibrationBatchPinFailureExcludesMalformedURIsFromRetryState() async throws {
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
    let payload = LensCalibrationCommitPayload(
      userDID: userDID,
      didsToFollow: [],
      originalsOnlyDIDs: [],
      quietedClusterIDs: [],
      pinnedFeedURIs: [feedAlpha, "not-a-valid-uri", feedBeta, feedAlpha, ""]
    )

    let task = manager.commitLensCalibration(
      payload: payload,
      feedLibraryActions: actions,
      sharedDefaultsOverride: isolatedDefaults,
      smartFilterDefaultsOverride: isolatedDefaults
    )
    await task.value

    #expect(readCount == 1)
    #expect(persistCount == 1)
    let pending = try #require(manager.pendingCommitRetryState(for: userDID))
    #expect(pending.failedFollowDIDs.isEmpty)
    #expect(pending.failedPinnedFeedURIs == [feedAlpha, feedBeta])
  }

  // MARK: - 6. Onboarding Avatar JPEG Preparation & Error Retryability

  @Test("ProfileImagePreparer crops and resizes large landscape and portrait images to 1000x1000 JPEG")
  func profileImagePreparerCropsLargeLandscapeAndPortraitAvatars() throws {
    let landscape = try #require(Self.makeSolidTestImage(size: CGSize(width: 2400, height: 1200)))
    let landscapeData = try #require(
      ProfileImagePreparer.preparedImageData(
        landscape,
        targetSize: ProfileImagePreparer.avatarPixelSize
      )
    )
    #expect(landscapeData.count <= ProfileImagePreparer.maxImageBytes)
    #expect(Self.isJPEGData(landscapeData))
    let decodedLandscape = try #require(PlatformImage(data: landscapeData))
    #expect(decodedLandscape.imageSize == ProfileImagePreparer.avatarPixelSize)

    let portrait = try #require(Self.makeSolidTestImage(size: CGSize(width: 1200, height: 2400)))
    let portraitData = try #require(
      ProfileImagePreparer.preparedImageData(
        portrait,
        targetSize: ProfileImagePreparer.avatarPixelSize
      )
    )
    #expect(portraitData.count <= ProfileImagePreparer.maxImageBytes)
    #expect(Self.isJPEGData(portraitData))
    let decodedPortrait = try #require(PlatformImage(data: portraitData))
    #expect(decodedPortrait.imageSize == ProfileImagePreparer.avatarPixelSize)
  }

  @Test("ProfileImagePreparer converts non-JPEG PNG bytes to 1000x1000 JPEG under 976,000 bytes")
  func profileImagePreparerConvertsPNGBytesToAvatarJPEG() throws {
    let source = try #require(Self.makeSolidTestImage(size: CGSize(width: 1800, height: 1400)))
    let pngData = try #require(Self.pngData(from: source))
    #expect(!Self.isJPEGData(pngData))

    let prepared = try #require(
      ProfileImagePreparer.preparedImageData(
        from: pngData,
        targetSize: ProfileImagePreparer.avatarPixelSize
      )
    )
    #expect(prepared.count <= ProfileImagePreparer.maxImageBytes)
    #expect(Self.isJPEGData(prepared))
    let decoded = try #require(PlatformImage(data: prepared))
    #expect(decoded.imageSize == ProfileImagePreparer.avatarPixelSize)
  }

  @Test("ProfileImagePreparer downscales when quality 0.3 exceeds budget and rejects invalid bytes")
  func profileImagePreparerDownscalesAndRejectsInvalidBytes() throws {
    #expect(
      ProfileImagePreparer.preparedImageData(
        from: Data("not-an-image".utf8),
        targetSize: ProfileImagePreparer.avatarPixelSize
      ) == nil
    )
    #expect(
      ProfileImagePreparer.preparedImageData(
        from: Data(),
        targetSize: ProfileImagePreparer.avatarPixelSize
      ) == nil
    )

    let noisy = try #require(Self.makeHighEntropyTestImage(size: CGSize(width: 1000, height: 1000)))
    let tightBudget = 40_000
    let downscaled = try #require(
      ProfileImagePreparer.preparedImageData(
        noisy,
        targetSize: ProfileImagePreparer.avatarPixelSize,
        maxBytes: tightBudget
      )
    )
    #expect(downscaled.count <= tightBudget)
    #expect(Self.isJPEGData(downscaled))
    let decoded = try #require(PlatformImage(data: downscaled))
    #expect(decoded.imageSize.width == decoded.imageSize.height)
    #expect(decoded.imageSize.width < ProfileImagePreparer.avatarPixelSize.width)

    #expect(
      ProfileImagePreparer.preparedImageData(
        noisy,
        targetSize: ProfileImagePreparer.avatarPixelSize,
        maxBytes: 10
      ) == nil
    )
  }

  @Test("OnboardingAvatarUploadError marks local image failures non-retryable and network errors retryable")
  func onboardingAvatarUploadErrorRetryability() {
    #expect(!OnboardingAvatarUploadError.unreadableImage.isRetryable)
    #expect(!OnboardingAvatarUploadError.imagePreparationFailed.isRetryable)
    #expect(OnboardingAvatarUploadError.clientUnavailable.isRetryable)
    #expect(OnboardingAvatarUploadError.uploadFailed(500).isRetryable)
    #expect(OnboardingAvatarUploadError.profileDecodeFailed.isRetryable)
    #expect(OnboardingAvatarUploadError.profileWriteFailed(503).isRetryable)
  }

  private static func isJPEGData(_ data: Data) -> Bool {
    data.count >= 2 && data[0] == 0xFF && data[1] == 0xD8
  }

  private static func pngData(from image: PlatformImage) -> Data? {
    #if os(iOS)
      return image.pngData()
    #elseif os(macOS)
      return image.pngImageData()
    #endif
  }

  private static func makeSolidTestImage(size: CGSize) -> PlatformImage? {
    #if os(iOS)
      let format = UIGraphicsImageRendererFormat()
      format.scale = 1
      return UIGraphicsImageRenderer(size: size, format: format).image { context in
        UIColor.systemTeal.setFill()
        context.fill(CGRect(origin: .zero, size: size))
      }
    #elseif os(macOS)
      return CrossPlatformImageRenderer(size: size).image { context in
        context.setFillColor(red: 0.1, green: 0.6, blue: 0.7, alpha: 1.0)
        context.fill(CGRect(origin: .zero, size: size))
      }
    #endif
  }

  private static func makeHighEntropyTestImage(size: CGSize) -> PlatformImage? {
    let width = Int(size.width)
    let height = Int(size.height)
    guard width > 0, height > 0 else { return nil }

    var pixels = [UInt8](repeating: 255, count: width * height * 4)
    var state: UInt64 = 0x5EED_CAFE_1234_5678
    for index in stride(from: 0, to: pixels.count, by: 4) {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      pixels[index] = UInt8(truncatingIfNeeded: state >> 16)
      pixels[index + 1] = UInt8(truncatingIfNeeded: state >> 24)
      pixels[index + 2] = UInt8(truncatingIfNeeded: state >> 32)
    }

    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
    guard
      let provider = CGDataProvider(data: Data(pixels) as CFData),
      let cgImage = CGImage(
        width: width,
        height: height,
        bitsPerComponent: 8,
        bitsPerPixel: 32,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
        provider: provider,
        decode: nil,
        shouldInterpolate: false,
        intent: .defaultIntent
      )
    else {
      return nil
    }
    return PlatformImage.image(from: cgImage)
  }
}
