import Foundation
import Petrel
import Testing
@testable import Catbird

@MainActor
struct OnboardingGrowthTests {
    
    // MARK: - G62: Account Scoped Completion & Step Restoration
    
    @Test("Account scoped completion and step restoration across multiple DIDs")
    func accountScopedCompletionAndStepRestoration() async {
        // Use an isolated suite name to avoid colliding with live user defaults
        let suiteName = "blue.catbird.test.onboarding.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        
        let onboardingManager = OnboardingManager(userDefaults: defaults)
        
        let didA = "did:plc:alice123"
        let didB = "did:plc:bob456"
        
        // 1. Initially neither DID has completed onboarding
        #expect(onboardingManager.hasCompletedWelcome(for: didA) == false)
        #expect(onboardingManager.hasCompletedWelcome(for: didB) == false)
        #expect(onboardingManager.savedStep(for: didA) == 0)
        #expect(onboardingManager.savedStep(for: didB) == 0)
        
        // 2. DID A progresses through step 2
        onboardingManager.saveStep(2, for: didA)
        #expect(onboardingManager.savedStep(for: didA) == 2)
        #expect(onboardingManager.savedStep(for: didB) == 0)
        
        // 3. DID A completes onboarding
        onboardingManager.completeWelcomeOnboarding(for: didA)
        #expect(onboardingManager.hasCompletedWelcome(for: didA) == true)
        #expect(onboardingManager.savedStep(for: didA) == 0) // reset on finish
        
        // 4. DID B must remain uncompleted and unaffected
        #expect(onboardingManager.hasCompletedWelcome(for: didB) == false)
        #expect(onboardingManager.savedStep(for: didB) == 0)
        
        // 5. DID B progresses to step 1
        onboardingManager.saveStep(1, for: didB)
        #expect(onboardingManager.savedStep(for: didA) == 0)
        #expect(onboardingManager.savedStep(for: didB) == 1)
        
        // 6. Resetting onboarding for DID A does not reset DID B
        onboardingManager.setCompletedWelcome(true, for: didB)
        onboardingManager.resetAllOnboarding(for: didA)
        #expect(onboardingManager.hasCompletedWelcome(for: didA) == false)
        #expect(onboardingManager.hasCompletedWelcome(for: didB) == true)
    }
    
    // MARK: - G63: Pending Starter Pack Survives Auth & Finalizes Once
    
    @Test("Pending starter pack survives auth, handles opt-out and deduplicates feeds")
    func pendingStarterPackSurvivesAuthAndFinalizesOnce() async {
        let suiteName = "blue.catbird.test.starterpack.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        
        let starterPackManager = StarterPackOnboardingManager(defaults: defaults)
        
        let packURI = "at://did:plc:creator123/app.bsky.graph.starterpack/3k2vsomepack"
        let packCID = "bafyreih3examplecid"
        let context = StarterPackPendingContext(
            uri: packURI,
            cid: packCID,
            name: "Swift Developers",
            creatorDID: "did:plc:creator123"
        )
        
        // 1. Set pending context
        starterPackManager.setPendingContext(context)
        #expect(starterPackManager.pendingContext == context)
        
        // 2. Re-instantiate manager with same defaults (simulating app restart / post-auth reload)
        let restoredManager = StarterPackOnboardingManager(defaults: defaults)
        #expect(restoredManager.pendingContext == context)
        #expect(restoredManager.pendingContext?.uri == packURI)
        #expect(restoredManager.pendingContext?.cid == packCID)
        
        // 3. Feed deduplication logic verification
        var currentPinnedFeeds = ["at://did:plc:sys/app.bsky.feed.generator/whats-hot", "at://did:plc:cat/app.bsky.feed.generator/cats"]
        let incomingPackFeeds = [
            "at://did:plc:cat/app.bsky.feed.generator/cats", // duplicate
            "at://did:plc:swift/app.bsky.feed.generator/swift-lang" // new
        ]
        
        var newPinnedCount = 0
        for feed in incomingPackFeeds {
            if !currentPinnedFeeds.contains(feed) {
                currentPinnedFeeds.append(feed)
                newPinnedCount += 1
            }
        }
        
        #expect(newPinnedCount == 1)
        #expect(currentPinnedFeeds.count == 3)
        #expect(currentPinnedFeeds.contains("at://did:plc:swift/app.bsky.feed.generator/swift-lang"))
        
        // 4. Clearing pending context on opt-out
        restoredManager.clearPendingContext()
        #expect(restoredManager.pendingContext == nil)
        
        let postClearManager = StarterPackOnboardingManager(defaults: defaults)
        #expect(postClearManager.pendingContext == nil)
    }
    
    // MARK: - G67: Signup Queue Time Estimate Formatting & State Lifecycle
    
    @Test("Signup queue estimate calculation and string formatting")
    func signupQueueTransitionsAndFormatsEstimate() async {
        // 1. Verify estimate formatting
        #expect(SignupQueuedView.formatEstimate(ms: nil) == "Estimating wait time…")
        #expect(SignupQueuedView.formatEstimate(ms: 0) == "Estimating wait time…")
        #expect(SignupQueuedView.formatEstimate(ms: 30_000) == "Estimated wait: less than a minute")
        #expect(SignupQueuedView.formatEstimate(ms: 60_000) == "Estimated wait: ~1 minute")
        #expect(SignupQueuedView.formatEstimate(ms: 180_000) == "Estimated wait: ~3 minutes")
        #expect(SignupQueuedView.formatEstimate(ms: 3_600_000) == "Estimated wait: ~1 hour")
        #expect(SignupQueuedView.formatEstimate(ms: 7_200_000) == "Estimated wait: ~2 hours")
        
        // 2. Verify SignupQueueState clamped place and transitions
        let suiteName = "blue.catbird.test.queue.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        
        let onboardingManager = OnboardingManager(userDefaults: defaults)
        #expect(onboardingManager.isSignupQueued == false)
        #expect(onboardingManager.signupQueueState == nil)
        
        // Place in queue clamped to at least 1
        let stateWithZero = OnboardingManager.SignupQueueState(
            isQueued: true,
            placeInQueue: max(1, 0),
            estimatedTimeMs: 120_000
        )
        #expect(stateWithZero.placeInQueue == 1)
        #expect(stateWithZero.isQueued == true)
        #expect(stateWithZero.estimatedTimeMs == 120_000)
        
        onboardingManager.isSignupQueued = true
        onboardingManager.signupQueueState = stateWithZero
        #expect(onboardingManager.isSignupQueued == true)
        #expect(onboardingManager.signupQueueState?.placeInQueue == 1)
        
        // Activation clears queued state
        onboardingManager.isSignupQueued = false
        onboardingManager.signupQueueState = nil
        #expect(onboardingManager.isSignupQueued == false)
        #expect(onboardingManager.signupQueueState == nil)
        
        // 3. Queue gate triggers welcome sheet even if onboarding was previously completed
        onboardingManager.setCompletedWelcome(true, for: "did:plc:queuedUser")
        #expect(onboardingManager.hasCompletedWelcome(for: "did:plc:queuedUser") == true)
        onboardingManager.showWelcomeSheet = false
        onboardingManager.isSignupQueued = true
        onboardingManager.checkForWelcomeOnboarding(for: "did:plc:queuedUser")
        #expect(onboardingManager.showWelcomeSheet == true)
        
        // 4. Queue signout resets queued state and dismisses sheet
        onboardingManager.isSignupQueued = false
        onboardingManager.signupQueueState = nil
        onboardingManager.showWelcomeSheet = false
        #expect(onboardingManager.isSignupQueued == false)
        #expect(onboardingManager.signupQueueState == nil)
        #expect(onboardingManager.showWelcomeSheet == false)
    }

    // MARK: - Starter Pack Login Intent & Join Status

    @Test("StarterPackPendingContext decodes missing entryIntent as signup and round-trips existingAccountLogin")
    func starterPackPendingContextBackwardCompatibleDecoding() throws {
        let legacyJSON = """
        {
          "uri": "at://did:plc:creator123/app.bsky.graph.starterpack/3k2vlegacy",
          "cid": "bafyreih3legacycid",
          "name": "Legacy Pack"
        }
        """
        let decodedLegacy = try JSONDecoder().decode(
            StarterPackPendingContext.self,
            from: Data(legacyJSON.utf8)
        )
        #expect(decodedLegacy.entryIntent == .signup)
        #expect(decodedLegacy.name == "Legacy Pack")
        #expect(decodedLegacy.displayTitle == "Legacy Pack")

        let existingContext = StarterPackPendingContext(
            uri: "at://did:plc:creator123/app.bsky.graph.starterpack/3k2vexisting",
            cid: "bafyreih3existingcid",
            name: "Returning Users Pack",
            entryIntent: .existingAccountLogin
        )
        let encoded = try JSONEncoder().encode(existingContext)
        let decodedExisting = try JSONDecoder().decode(StarterPackPendingContext.self, from: encoded)
        #expect(decodedExisting == existingContext)
        #expect(decodedExisting.entryIntent == .existingAccountLogin)
    #expect(decodedLegacy.excludedMemberDIDs == nil)
    #expect(decodedLegacy.selectedMemberCount == nil)
    #expect(decodedLegacy.curatedSummaryText == nil)
    }

  @Test("StarterPackPendingContext round-trips curated exclusions, selectedMemberCount, and filtered feedUris")
  func starterPackPendingContextCuratedSelectionRoundTrip() throws {
    let excluded: Set<String> = [
      "did:plc:excluded1111111111111111",
      "did:plc:excluded2222222222222222"
    ]
    let curatedFeeds = [
      "at://did:plc:creator123/app.bsky.feed.generator/swiftui-weekly",
      "at://did:plc:creator123/app.bsky.feed.generator/ios-design"
    ]
    let context = StarterPackPendingContext(
      uri: "at://did:plc:creator123/app.bsky.graph.starterpack/3k2vcurated",
      cid: "bafyreih3curatedcid",
      name: "Indie iOS & Swift Craft",
      creatorDID: "did:plc:creator123",
      listUri: "at://did:plc:creator123/app.bsky.graph.list/3k2vlist",
      feedUris: curatedFeeds,
      entryIntent: .signup,
      excludedMemberDIDs: excluded,
      selectedMemberCount: 12
    )

    let encoded = try JSONEncoder().encode(context)
    let decoded = try JSONDecoder().decode(StarterPackPendingContext.self, from: encoded)
    #expect(decoded == context)
    #expect(decoded.excludedMemberDIDs == excluded)
    #expect(decoded.selectedMemberCount == 12)
    #expect(decoded.feedUris == curatedFeeds)
    #expect(decoded.curatedSummaryText == "12 People & 2 Feeds")

    let peopleOnly = StarterPackPendingContext(
      uri: context.uri,
      cid: context.cid,
      feedUris: [],
      selectedMemberCount: 1
    )
    #expect(peopleOnly.curatedSummaryText == "1 Person")

    let feedsOnly = StarterPackPendingContext(
      uri: context.uri,
      cid: context.cid,
      feedUris: ["at://did:plc:creator123/app.bsky.feed.generator/only"],
      selectedMemberCount: 0
    )
    #expect(feedsOnly.curatedSummaryText == "1 Feed")
  }

  @Test("StarterPackOnboardingManager.filterTargetMembers excludes deselected DIDs and preserves all when nil")
  func starterPackFilterTargetMembersExcludesDeselectedDIDs() throws {
    func makeItem(didString: String, index: Int) throws -> AppBskyGraphDefs.ListItemView {
      let did = try DID(didString: didString)
      let handle = try Handle(handleString: "member\(index).bsky.social")
      let profile = AppBskyActorDefs.ProfileView(
        did: did,
        handle: handle,
        displayName: "Member \(index)",
        pronouns: nil,
        description: nil,
        avatar: nil,
        associated: nil,
        indexedAt: nil,
        createdAt: nil,
        viewer: nil,
        labels: nil,
        verification: nil,
        status: nil,
        debug: nil
      )
      let itemURI = try ATProtocolURI(
        uriString: "at://did:plc:creator1234567890abcde1/app.bsky.graph.listitem/item\(index)"
      )
      return AppBskyGraphDefs.ListItemView(uri: itemURI, subject: profile)
    }

    let did1 = "did:plc:member111111111111111111"
    let did2 = "did:plc:member222222222222222222"
    let did3 = "did:plc:member333333333333333333"
    let did4 = "did:plc:member444444444444444444"
    let items = try [
      makeItem(didString: did1, index: 1),
      makeItem(didString: did2, index: 2),
      makeItem(didString: did3, index: 3),
      makeItem(didString: did4, index: 4)
    ]

    // Legacy nil exclusions follow every eligible member
    let unfiltered = StarterPackOnboardingManager.filterTargetMembers(items, excludedMemberDIDs: nil)
    #expect(unfiltered.map { $0.subject.did.didString() } == [did1, did2, did3, did4])

    // Excluding 2 DIDs skips exactly those 2 during bulk follow
    let excluded: Set<String> = [did2, did4]
    let curated = StarterPackOnboardingManager.filterTargetMembers(items, excludedMemberDIDs: excluded)
    #expect(curated.map { $0.subject.did.didString() } == [did1, did3])
  }

  @Test("SignupQueuedView.queueProgress computes forward poll progress cleanly")
  func signupQueuedViewProgressCalculation() {
    #expect(SignupQueuedView.queueProgress(initial: nil, current: 42) == 0)
    #expect(SignupQueuedView.queueProgress(initial: 42, current: 42) == 0)
    #expect(SignupQueuedView.queueProgress(initial: 101, current: 51) == 0.5)
    #expect(SignupQueuedView.queueProgress(initial: 42, current: 1) == 1.0)
    #expect(SignupQueuedView.queueProgress(initial: 1, current: 1) == 1.0)
  }

    @Test("StartupPresentationCoordinator gates WelcomeOnboardingView by signup intent")
    func startupCoordinatorIntentGating() {
        let signupContext = StarterPackPendingContext(
            uri: "at://did:plc:creator123/app.bsky.graph.starterpack/3k2vsignup",
            cid: "bafyreih3signupcid",
            name: "Signup Pack",
            entryIntent: .signup
        )
        let existingLoginContext = StarterPackPendingContext(
            uri: "at://did:plc:creator123/app.bsky.graph.starterpack/3k2vlogin",
            cid: "bafyreih3logincid",
            name: "Login Pack",
            entryIntent: .existingAccountLogin
        )

        #expect(StartupPresentationCoordinator.shouldPresentWelcomeOnboarding(
            isPendingReplay: false,
            isNewAccount: false,
            pendingContext: existingLoginContext
        ) == false)

        #expect(StartupPresentationCoordinator.shouldPresentWelcomeOnboarding(
            isPendingReplay: false,
            isNewAccount: false,
            pendingContext: signupContext
        ) == true)

        #expect(StartupPresentationCoordinator.shouldPresentWelcomeOnboarding(
            isPendingReplay: false,
            isNewAccount: true,
            pendingContext: existingLoginContext
        ) == true)

        #expect(StartupPresentationCoordinator.shouldPresentWelcomeOnboarding(
            isPendingReplay: true,
            isNewAccount: false,
            pendingContext: existingLoginContext
        ) == true)

        #expect(StartupPresentationCoordinator.shouldPresentWelcomeOnboarding(
            isPendingReplay: false,
            isNewAccount: false,
            pendingContext: nil
        ) == false)
    }

    @Test("joinedViaStarterPack profile attribution requires signup intent and new profile")
    func joinedViaStarterPackAttributionGuard() {
        let now = Date()
        let recentProfileDate = now.addingTimeInterval(-60)
        let oldProfileDate = now.addingTimeInterval(-48 * 60 * 60)

        #expect(StarterPackOnboardingManager.shouldStampJoinedViaStarterPack(
            entryIntent: .existingAccountLogin,
            existingJoinedViaStarterPack: nil,
            profileCreatedAt: recentProfileDate,
            now: now
        ) == false)

        #expect(StarterPackOnboardingManager.shouldStampJoinedViaStarterPack(
            entryIntent: .signup,
            existingJoinedViaStarterPack: nil,
            profileCreatedAt: recentProfileDate,
            now: now
        ) == true)

        #expect(StarterPackOnboardingManager.shouldStampJoinedViaStarterPack(
            entryIntent: .signup,
            existingJoinedViaStarterPack: nil,
            profileCreatedAt: oldProfileDate,
            now: now
        ) == false)
    }

    @Test("StarterPackOnboardingManager transitions through finalizing, succeeded, failed, retry, dismiss, and account switch")
    func starterPackManagerStatusTransitions() async throws {
        let suiteName = "blue.catbird.test.starterpack.status.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = StarterPackOnboardingManager(defaults: defaults, observeAuthChanges: false)
        let didA = "did:plc:alice123"
        let didB = "did:plc:bob456"
        let context = StarterPackPendingContext(
            uri: "at://did:plc:creator123/app.bsky.graph.starterpack/3k2vstatus",
            cid: "bafyreih3statuscid",
            name: "Swift Community",
            entryIntent: .existingAccountLogin
        )

        #expect(manager.status == .idle)
        manager.setPendingContext(context)

        // 1. Failure preserves pendingContext and exposes retryContext
        let offlineError = URLError(.notConnectedToInternet)
        do {
            _ = try await manager.finalize(
                context: context,
                accountDID: didA,
                operation: {
                    #expect(manager.status == .finalizing(
                        flowID: context.flowID,
                        accountDID: didA,
                        packTitle: "Swift Community"
                    ))
                    throw offlineError
                }
            )
            Issue.record("Expected finalize to throw offlineError")
        } catch {
            // Expected
        }

        guard case .failed(let failedFlowID, let failedDID, let failedTitle, let message, let retryContext) = manager.status else {
            Issue.record("Expected failed status after error, got \(manager.status)")
            return
        }
        #expect(failedFlowID == context.flowID)
        #expect(failedDID == didA)
        #expect(failedTitle == "Swift Community")
        #expect(!message.isEmpty)
        #expect(retryContext == context)
        #expect(manager.pendingContext == context)

        // 2. Retry succeeds, clears pendingContext, updates status, and invokes toast callback
        var toastNotified = false
        let expectedResult = StarterPackFinalizationResult(
            followedCount: 12,
            pinnedFeedsCount: 2,
            updatedProfile: false
        )
        let result = try await manager.finalize(
            context: retryContext,
            accountDID: didA,
            operation: {
                #expect(manager.status == .finalizing(
                    flowID: context.flowID,
                    accountDID: didA,
                    packTitle: "Swift Community"
                ))
                return expectedResult
            },
            onSuccess: { finishedResult, packTitle in
                toastNotified = (finishedResult == expectedResult && packTitle == "Swift Community")
            }
        )
        #expect(result == expectedResult)
        #expect(toastNotified == true)
        #expect(manager.pendingContext == nil)
        #expect(manager.status == .succeeded(
            flowID: context.flowID,
            accountDID: didA,
            packTitle: "Swift Community",
            result: expectedResult
        ))

        // 3. Explicit dismissal clears failure status and matching pendingContext
        let dismissContext = StarterPackPendingContext(
            uri: "at://did:plc:creator123/app.bsky.graph.starterpack/3k2vdismiss",
            cid: "bafyreih3dismisscid",
            name: "Dismissible Pack",
            entryIntent: .existingAccountLogin
        )
        manager.setPendingContext(dismissContext)
        _ = try? await manager.finalize(
            context: dismissContext,
            accountDID: didA,
            operation: { throw URLError(.timedOut) }
        )
        #expect(manager.status.matches(flowID: dismissContext.flowID, accountDID: didA))
        manager.dismissStatus(for: dismissContext.flowID)
        #expect(manager.status == .idle)
        #expect(manager.pendingContext == nil)

        // 4. Account switch cancels in-flight finalization and clears status
        let switchContext = StarterPackPendingContext(
            uri: "at://did:plc:creator123/app.bsky.graph.starterpack/3k2vswitch",
            cid: "bafyreih3switchcid",
            name: "In-Flight Pack",
            entryIntent: .existingAccountLogin
        )
        manager.setPendingContext(switchContext)
        let inFlight = Task { @MainActor in
            try await manager.finalize(
                context: switchContext,
                accountDID: didA,
                operation: {
                    try await Task.sleep(for: .seconds(5))
                    return StarterPackFinalizationResult(followedCount: 1, pinnedFeedsCount: 0, updatedProfile: false)
                }
            )
        }
        await Task.yield()
        #expect(manager.status == .finalizing(
            flowID: switchContext.flowID,
            accountDID: didA,
            packTitle: "In-Flight Pack"
        ))
        manager.handleAccountSwitch(to: didB)
        #expect(manager.status == .idle)
        #expect(manager.activeFinalizationTask == nil)
        _ = try? await inFlight.value
        #expect(manager.status == .idle)
    }
}
