import Foundation
import Testing

@testable import Catbird

@Suite("Welcome setup boundaries")
@MainActor
struct WelcomeSetupSafetyTests {
  private let viewer = "did:plc:viewer"
  private let otherViewer = "did:plc:other"
  private let pack = StarterPackPendingContext(
    uri: "at://did:plc:creator/app.bsky.graph.starterpack/pack", cid: "example", name: "Birders")

  @Test("A persisted request without an authenticated window cannot start a join")
  func restoredRequestHasNoOwner() throws {
    let suite = "test.welcome.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let signedOut = StarterPackOnboardingManager(defaults: defaults, observeAuthChanges: false)
    signedOut.setPendingContext(pack)

    let restored = StarterPackOnboardingManager(defaults: defaults, observeAuthChanges: false)
    #expect(restored.pendingContext == pack)
    #expect(restored.pendingJoin(flowID: nil, viewer: otherViewer, signupReady: true) == nil)
    #expect(restored.pendingJoin(flowID: pack.flowID, viewer: otherViewer, signupReady: true) == nil)
    #expect(!restored.bindPendingJoin(flowID: UUID(), accountDID: otherViewer))
    #expect(!restored.bindPendingJoin(flowID: pack.flowID, accountDID: ""))
    #expect(restored.status == .idle)
  }

  @Test("An accepted signup starts once, only for the originating account and after activation")
  func signupUsesExactOwner() async throws {
    let suite = "test.welcome.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let manager = StarterPackOnboardingManager(defaults: defaults, observeAuthChanges: false)
    manager.setPendingContext(pack)
    #expect(manager.bindPendingJoin(flowID: pack.flowID, accountDID: viewer))
    #expect(!manager.bindPendingJoin(flowID: pack.flowID, accountDID: otherViewer))
    #expect(manager.pendingJoin(flowID: pack.flowID, viewer: viewer, signupReady: false) == nil)
    #expect(manager.pendingJoin(flowID: nil, viewer: viewer, signupReady: true) == nil)
    #expect(manager.pendingJoin(flowID: UUID(), viewer: viewer, signupReady: true) == nil)
    #expect(manager.pendingJoin(flowID: pack.flowID, viewer: otherViewer, signupReady: true) == nil)
    #expect(manager.pendingJoin(flowID: pack.flowID, viewer: viewer, signupReady: true) == pack)
    #expect(manager.status == .idle)

    let result = StarterPackFinalizationResult(followedCount: 1, pinnedFeedsCount: 0, updatedProfile: false)
    let wrongAccount = try? await manager.finalize(
      context: pack, accountDID: otherViewer,
      operation: {
        Issue.record("A join must not run on a different account")
        return result
      })
    #expect(wrongAccount == nil)
    let completed = try await manager.finalize(
      context: pack, accountDID: viewer,
      operation: {
        #expect(manager.status.matches(flowID: pack.flowID, accountDID: viewer))
        #expect(manager.pendingJoin(flowID: pack.flowID, viewer: viewer, signupReady: true) == nil)
        return result
      })
    #expect(completed == result)
    #expect(manager.pendingContext == nil)
    #expect(!manager.status.matches(flowID: nil, accountDID: viewer))
    #expect(!manager.status.matches(flowID: pack.flowID, accountDID: otherViewer))
    #expect(manager.pendingJoin(flowID: pack.flowID, viewer: viewer, signupReady: true) == nil)
  }

  @Test("An explicit existing-account join can finish without Welcome. Retry requires the same flow")
  func failedJoinCannotMoveAccounts() async throws {
    let suite = "test.welcome.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let manager = StarterPackOnboardingManager(defaults: defaults, observeAuthChanges: false)
    let context = StarterPackPendingContext(uri: pack.uri, cid: pack.cid, entryIntent: .existingAccountLogin)
    manager.setPendingContext(context)
    #expect(manager.bindPendingJoin(flowID: context.flowID, accountDID: viewer))
    #expect(manager.pendingJoin(flowID: context.flowID, viewer: viewer, signupReady: false) == context)
    _ = try? await manager.finalize(
      context: context, accountDID: viewer, operation: { throw URLError(.timedOut) })
    #expect(manager.pendingJoin(flowID: context.flowID, viewer: viewer, signupReady: true) == nil)
    #expect(manager.pendingJoin(flowID: context.flowID, viewer: viewer, signupReady: true, retry: true) == context)
    #expect(manager.pendingJoin(flowID: context.flowID, viewer: otherViewer, signupReady: true, retry: true) == nil)
    manager.handleAccountSwitch(to: otherViewer)
    #expect(manager.status == .idle)
    #expect(manager.pendingContext == nil)
    #expect(manager.joinAccountDID == nil)
    #expect(!manager.bindPendingJoin(flowID: context.flowID, accountDID: otherViewer))
  }

  @Test("Replay cannot restore, overwrite or finish an interrupted first-run setup")
  func replayIsEphemeral() throws {
    let suite = "test.welcome.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let manager = OnboardingManager(accountDID: viewer, userDefaults: defaults)
    let firstRun = WelcomeSetupProgress(manager: manager, viewer: viewer, isReplay: false)
    let replay = WelcomeSetupProgress(manager: manager, viewer: viewer, isReplay: true)
    var snapshot = OnboardingManager.ExplorerSelectionSnapshot(communities: [.init(communityId: 7, weight: 1)])
    snapshot.catalogVersion = "catalog"
    firstRun.save(step: 2, snapshot: snapshot)
    #expect(replay.savedStep(requested: 2) == 0)
    #expect(replay.snapshot == nil)
    replay.save(step: 0)
    replay.save(step: 2, snapshot: .init())
    replay.skip(step: "spatialPrimer", follows: 0, hasStarterPack: false)
    #expect(firstRun.snapshot == snapshot)
    #expect(firstRun.savedStep(requested: nil) == 2)
    #expect(!manager.hasCompletedWelcome(for: viewer))
    #expect(!manager.showResumableLensPill)
    firstRun.save(step: 1)
    #expect(firstRun.snapshot == nil)
    #expect(firstRun.savedStep(requested: nil) == 1)
  }

  @Test("Skip only changes the landing feed after a confirmed zero follows and no accepted pack")
  func skipPreservesTimelineUnlessEmpty() throws {
    let suite = "test.welcome.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    struct Scenario {
      let follows: Int?
      let pack: Bool
      let route: Bool
    }
    let samples = [
      Scenario(follows: nil, pack: false, route: false),
      Scenario(follows: 1, pack: false, route: false),
      Scenario(follows: 0, pack: true, route: false),
      Scenario(follows: 0, pack: false, route: true)
    ]
    for (index, sample) in samples.enumerated() {
      let account = "did:plc:welcome\(index)"
      let manager = OnboardingManager(accountDID: account, userDefaults: defaults)
      let progress = WelcomeSetupProgress(manager: manager, viewer: account, isReplay: false)
      progress.save(step: 2, snapshot: .init())
      progress.skip(step: "lensCalibration", follows: sample.follows, hasStarterPack: sample.pack)
      #expect(manager.hasCompletedWelcome(for: account))
      #expect(manager.isEditorialCalmLandingActive(for: account) == sample.route)
      #expect(manager.showResumableLensPill == sample.route)
      #expect(progress.snapshot == nil)
      #expect(progress.savedStep(requested: nil) == 0)
    }
  }
}
