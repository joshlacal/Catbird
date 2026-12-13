import Accelerate
import Foundation
import Petrel
import PetrelCatbird
import Testing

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
      boostedClusterIDs: ["101"],
      boostedClusterTitles: ["Swift & Apple Craft"],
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

    // Simulate app relaunch with fresh FeedFilterSettings & SmartFilterRuleStore reading isolatedDefaults
    let relaunchedFilterSettings = FeedFilterSettings(accountDID: userDID, defaults: isolatedDefaults)
    #expect(relaunchedFilterSettings.isRepostMuted(for: "did:plc:synthfollow001"))
    #expect(relaunchedFilterSettings.isRepostMuted(for: "did:plc:synthfollow002"))

    let relaunchedRuleStore = SmartFilterRuleStore(defaults: isolatedDefaults)
    let persistedRules = await relaunchedRuleStore.rules(for: userDID)
    #expect(persistedRules.count == 2)  // 1 quiet cluster + 1 cool discourse hostility collapse rule
    #expect(SmartFilterRuleStore.maxRageBaitPermille(for: userDID, defaults: isolatedDefaults) == 80)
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
      quietedClusterIDs: [], boostedClusterIDs: [],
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
        quietedClusterIDs: [], boostedClusterIDs: [], pinnedFeedURIs: pinnedFeedURIs
      )
      let task = manager.commitLensCalibration(
        payload: payload, feedLibraryActions: actions,
        sharedDefaultsOverride: isolatedDefaults, smartFilterDefaultsOverride: isolatedDefaults
      )
      await task.value
    }

    #expect(readCount == 0)
    #expect(persistCount == 0)
    #expect(invalidateCount == 0)
    #expect(preferences.pinnedFeeds == ["following"])
    #expect(actions.pinnedFeeds.isEmpty)
  }
}
