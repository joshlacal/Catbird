import Foundation
import PetrelCatbird
import Testing

@testable import Catbird

@Suite("Welcome request boundaries")
@MainActor
struct CommunityWelcomeExitTests {
  private let viewer = "did:plc:welcome"
  // Outside the featured catalog so that restoring it must await a detail request.
  private let communityID = 901

  @MainActor
  private final class Requests {
    var accountChanged = false
    var details = 0
    var lineups = 0
  }

  enum Scenario: CaseIterable, Sendable {
    case empty, expired, skipDuringCatalog, skipDuringDetail, switchAccount, cancel, resume
  }

  @Test(
    "A failed follow lookup only allows a lineup for a current, explicitly selected draft", arguments: Scenario.allCases
  )
  func failedFollowLookup(_ scenario: Scenario) async throws {
    let suite = "test.welcome.exit.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let manager = OnboardingManager(accountDID: viewer, userDefaults: defaults)
    let progress = WelcomeSetupProgress(manager: manager, viewer: viewer, isReplay: false)
    let service = OnboardingIntelligenceTests.MockIntelligenceService()
    let model = SceneOnboardingViewModel(service: service)
    let requests = Requests()
    service.solveStarted = { requests.lineups += 1 }
    var draft = OnboardingManager.ExplorerSelectionSnapshot(
      communities: scenario == .empty ? [] : [.init(communityId: communityID, weight: 1)])
    draft.catalogVersion = scenario == .expired ? "previous" : service.catalogVersion
    progress.save(step: 2, snapshot: draft)
    let step = progress.savedStep(requested: nil)
    let skip = { progress.skip(step: "lensCalibration", follows: nil, hasStarterPack: false) }
    if scenario == .skipDuringCatalog { service.catalogStarted = { skip() } }

    // nil is the live lookup's failure result. It must not trigger another follow lookup.
    await progress.loadExplorer(model, seeds: nil) { _ in Issue.record("Unexpected warm start") }
    #expect(service.seedRequests.isEmpty)
    #expect(service.catalogRequests == [[]])
    #expect(model.catalogVersion == service.catalogVersion)

    // Install the callback on the same actor before yielding to the restore task.
    let restore = Task { @MainActor in
      await progress.restoreSelections(
        in: model, step: step,
        ifCurrent: { !requests.accountChanged },
        awaitingCatalog: { Issue.record("Catalog already loaded") })
    }
    service.detailStarted = {
      requests.details += 1
      switch scenario {
      case .skipDuringDetail: skip()
      case .switchAccount: requests.accountChanged = true
      case .cancel: restore.cancel()
      default: break
      }
    }
    await restore.value
    service.detailStarted = nil
    let needsDetail = ![Scenario.empty, .expired, .skipDuringCatalog].contains(scenario)
    #expect(requests.details == (needsDetail ? 1 : 0))
    #expect(requests.lineups == (scenario == .resume ? 1 : 0))

    if scenario == .skipDuringCatalog || scenario == .skipDuringDetail {
      #expect(manager.hasCompletedWelcome(for: viewer))
      #expect(progress.snapshot == nil)
      #expect(!manager.isEditorialCalmLandingActive(for: viewer))
    }
    checkRequests(scenario, model: model, service: service)
  }

  private func checkRequests(
    _ scenario: Scenario, model: SceneOnboardingViewModel, service: OnboardingIntelligenceTests.MockIntelligenceService
  ) {
    if scenario == .resume {
      #expect(service.lastSolveInput?.selections.map(\.communityId) == [communityID])
      #expect(service.lastSolveInput?.seedFollowDids == nil)
    } else {
      #expect(service.lastSolveInput == nil)
      #expect(model.setupOptions(for: viewer) == nil)
    }
    #expect(service.comparisonRequests == 0)
    #expect(service.previewRequests == 0)
    #expect(service.writes == 0)
  }
}
