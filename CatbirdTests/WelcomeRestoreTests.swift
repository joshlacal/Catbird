import Foundation
import Testing

@testable import Catbird

@Suite("Signed-in Welcome restoration")
@MainActor
struct WelcomeRestoreTests {
  private let viewer = "did:plc:first"
  private let other = "did:plc:second"

  private struct Session {
    let defaults: UserDefaults
    let packs: StarterPackOnboardingManager

    @MainActor
    func open(_ did: String) -> OnboardingManager {
      OnboardingManager(accountDID: did, userDefaults: defaults)
    }

    @MainActor
    func prepare(_ manager: OnboardingManager, for did: String) -> Bool {
      StartupPresentationCoordinator.prepareWelcome(
        for: did, onboarding: manager, packs: packs, defaults: defaults)
    }
  }

  private func withSession(_ run: (Session) -> Void) throws {
    let suite = "test.welcome.restore.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let packs = StarterPackOnboardingManager(defaults: defaults, observeAuthChanges: false)
    run(Session(defaults: defaults, packs: packs))
  }

  @Test("Normal signup survives interruption at the primer, explorer and preview without a starter pack")
  func resumeSignup() throws {
    try withSession { session in
      let first = session.open(viewer)
      NewAccountOnboardingMarker.markSignupStarted(defaults: session.defaults)
      #expect(!session.prepare(first, for: other))
      #expect(session.prepare(first, for: viewer))
      #expect(!NewAccountOnboardingMarker.consumeRecentSignup(defaults: session.defaults))
      let primer = session.open(viewer)
      #expect(session.prepare(primer, for: viewer))
      WelcomeSetupProgress(manager: primer, viewer: viewer, isReplay: false).save(step: 1)
      let explorer = session.open(viewer)
      #expect(session.prepare(explorer, for: viewer))
      var snapshot = OnboardingManager.ExplorerSelectionSnapshot(communities: [.init(communityId: 0, weight: 1)])
      snapshot.catalogVersion = "current"
      WelcomeSetupProgress(manager: explorer, viewer: viewer, isReplay: false).save(step: 2, snapshot: snapshot)
      let existing = session.open(other)
      #expect(!session.prepare(existing, for: other))
      #expect(existing.hasCompletedWelcome(for: other))
      #expect(existing.savedExplorerSnapshot(for: other) == nil)
      let preview = session.open(viewer)
      #expect(session.prepare(preview, for: viewer))
      #expect(!preview.isManualWelcomeReplay)
      let resumed = WelcomeSetupProgress(manager: preview, viewer: viewer, isReplay: false)
      #expect(resumed.savedStep(requested: nil) == 2)
      #expect(resumed.restoration(step: 2, catalogVersion: "") == .awaitingCatalog)
      #expect(resumed.restoration(step: 2, catalogVersion: "current") == .ready(snapshot))
      #expect(resumed.snapshot == snapshot)
      preview.completeWelcomeOnboarding(for: viewer)
      NewAccountOnboardingMarker.markSignupStarted(defaults: session.defaults)
      #expect(!session.prepare(session.open(viewer), for: viewer))
      #expect(!NewAccountOnboardingMarker.consumeRecentSignup(defaults: session.defaults))
      #expect(resumed.snapshot == nil)
    }
  }

  @Test("Only an incomplete versioned preview can resume without an explicit first-run marker")
  func upgradeDraft() throws {
    try withSession { session in
      let versioned = session.open(viewer)
      var snapshot = OnboardingManager.ExplorerSelectionSnapshot(communities: [.init(communityId: 3, weight: 1)])
      let legacy = session.open(other)
      WelcomeSetupProgress(manager: legacy, viewer: other, isReplay: false).save(step: 2, snapshot: snapshot)
      snapshot.catalogVersion = "current"
      WelcomeSetupProgress(manager: versioned, viewer: viewer, isReplay: false).save(step: 2, snapshot: snapshot)
      #expect(!session.prepare(session.open(other), for: other))
      #expect(session.prepare(session.open(viewer), for: viewer))
      versioned.markWelcomeComplete(for: viewer, skippedAtStep: "lensCalibration")
      #expect(!session.prepare(session.open(viewer), for: viewer))
      #expect(versioned.savedExplorerSnapshot(for: viewer) == nil)
    }
  }

  @Test("A stored signup pack only starts Welcome for the account bound by the receiving scene")
  func boundPack() throws {
    try withSession { session in
      let pack = StarterPackPendingContext(uri: "at://did:plc:creator/app.bsky.graph.starterpack/p", cid: "example")
      session.packs.setPendingContext(pack)
      #expect(!session.prepare(session.open(other), for: other))
      #expect(session.packs.bindPendingJoin(flowID: pack.flowID, accountDID: viewer))
      #expect(session.prepare(session.open(viewer), for: viewer))
      session.packs.clearPendingContext()
      #expect(session.prepare(session.open(viewer), for: viewer))
    }
  }

  @Test("Manual replay does not create an interrupted first run")
  func replay() throws {
    try withSession { session in
      let manager = session.open(viewer)
      manager.resetAllOnboarding(for: viewer)
      #expect(session.prepare(manager, for: viewer))
      #expect(manager.isManualWelcomeReplay)
      #expect(!session.prepare(session.open(viewer), for: viewer))
    }
  }

  @Test("An unsuccessful signup cannot mark another login as new or cancel a later signup")
  func cancelSignup() throws {
    try withSession { session in
      let started = NewAccountOnboardingMarker.markSignupStarted(defaults: session.defaults)
      NewAccountOnboardingMarker.finishAttempt(startedAt: started, signedIn: false, defaults: session.defaults)
      #expect(!session.prepare(session.open(other), for: other))
      let later = NewAccountOnboardingMarker.markSignupStarted(defaults: session.defaults)
      NewAccountOnboardingMarker.finishAttempt(startedAt: later - 1, signedIn: false, defaults: session.defaults)
      NewAccountOnboardingMarker.finishAttempt(startedAt: later, signedIn: true, defaults: session.defaults)
      #expect(session.prepare(session.open(viewer), for: viewer))
    }
  }
}
