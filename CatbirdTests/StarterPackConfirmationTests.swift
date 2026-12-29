import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Starter pack confirmation")
@MainActor
struct StarterPackConfirmationTests {
  private let confirmation = StarterPackConfirmation()
  private let pack = StarterPackPendingContext(
    uri: "at://did:plc:creator/app.bsky.graph.starterpack/pack", cid: "first", selectedMemberDIDs: ["did:plc:first"]
  )

  @Test("Declining the pack while loading prevents a late signup join")
  func declineWhileLoading() async throws {
    let suite = "test.pack.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let manager = StarterPackOnboardingManager(defaults: defaults, observeAuthChanges: false)
    let page = try await start(pack, manager: manager)
    confirmation.continueWithoutPack(manager: manager)
    await page.complete()

    #expect(confirmation.task == nil)
    #expect(manager.activeFlowID == nil)
    #expect(manager.pendingContext == nil)
    #expect(!manager.bindPendingJoin(flowID: pack.flowID, accountDID: "did:plc:viewer"))
    let restored = StarterPackOnboardingManager(defaults: defaults, observeAuthChanges: false)
    #expect(restored.pendingContext == nil)
  }

  @Test("Disappearance cancels the result even if the same flow is still active")
  func disappearWhileLoading() async throws {
    let suite = "test.pack.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let manager = StarterPackOnboardingManager(defaults: defaults, observeAuthChanges: false)
    let page = try await start(pack, manager: manager)
    confirmation.cancel()
    await page.complete()

    #expect(manager.activeFlowID == pack.flowID)
    #expect(manager.pendingContext == nil)
    #expect(confirmation.task == nil)
  }

  @Test("A fresh choice on the same sheet survives the previous page completing")
  func cancelThenRejoinSameFlow() async throws {
    let suite = "test.pack.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let manager = StarterPackOnboardingManager(defaults: defaults, observeAuthChanges: false)
    let first = try await start(pack, manager: manager)
    confirmation.continueWithoutPack(manager: manager)
    let revised = StarterPackPendingContext(
      flowID: pack.flowID, uri: pack.uri, cid: pack.cid, entryIntent: .existingAccountLogin,
      selectedMemberDIDs: ["did:plc:revised"])
    let retry = try await start(revised, manager: manager)
    await first.complete()

    #expect(manager.activeFlowID == revised.flowID)
    #expect(manager.pendingContext == nil)
    #expect(confirmation.task == retry.task)
    await retry.complete()
    #expect(confirmation.task == nil)
    #expect(manager.pendingContext == revised)
    #expect(manager.bindPendingJoin(flowID: revised.flowID, accountDID: "did:plc:viewer"))
  }

  @Test("A newer flow survives an earlier sheet finishing and closing")
  func replacedFlowKeepsSelection() async throws {
    let suite = "test.pack.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let manager = StarterPackOnboardingManager(defaults: defaults, observeAuthChanges: false)
    let page = try await start(pack, manager: manager)
    let replacement = StarterPackPendingContext(uri: pack.uri, cid: "replacement")
    manager.setPendingContext(replacement)
    await page.complete()
    #expect(confirmation.task == nil)
    #expect(manager.pendingContext == replacement)
    confirmation.abandon(flowID: pack.flowID, manager: manager)
    #expect(manager.activeFlowID == replacement.flowID)
    #expect(manager.pendingContext == replacement)
  }

  @Test("A failed page can be retried without committing partial results")
  func failedPageAllowsRetry() async throws {
    let suite = "test.pack.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let manager = StarterPackOnboardingManager(defaults: defaults, observeAuthChanges: false)
    let first = try await start(pack, manager: manager)
    await first.complete(success: false)
    #expect(confirmation.task == nil)
    #expect(manager.pendingContext == nil)
    let retry = try await start(pack, manager: manager)
    await retry.complete()
    #expect(manager.pendingContext == pack)
  }

  @Test("Dismissing the first window cannot discard the second window's later confirmation")
  func oldWindowDismissesWhileNewJoinLoads() async throws {
    let suite = "test.pack.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let manager = StarterPackOnboardingManager(defaults: defaults, observeAuthChanges: false)
    let (window, earlier) = try presentedPack()
    manager.setPendingContext(earlier)
    let page = try await start(pack, manager: manager)
    #expect(manager.pendingContext == nil)
    #expect(StarterPackOnboardingManager(defaults: defaults, observeAuthChanges: false).pendingContext == nil)

    window.unauthenticatedStarterPackItem = nil
    window.dismissStarterPackIfOwned(using: manager)
    #expect(manager.activeFlowID == pack.flowID)
    await page.complete()
    #expect(manager.pendingContext == pack)
    #expect(manager.bindPendingJoin(flowID: pack.flowID, accountDID: "did:plc:viewer"))
  }

  @Test("An older pending selection and newer active flow are dismissed independently")
  func pendingAndActiveOwnersDiffer() throws {
    let suite = "test.pack.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let manager = StarterPackOnboardingManager(defaults: defaults, observeAuthChanges: false)
    let (window, earlier) = try presentedPack()
    manager.setPendingContext(earlier)
    manager.setActiveFlowID(pack.flowID)
    window.dismissStarterPackIfOwned(using: manager)
    #expect(manager.pendingContext == nil)
    #expect(manager.activeFlowID == pack.flowID)
    #expect(window.starterPackFlowID == nil)
    #expect(window.pendingLaunchURL == nil)
  }

  @Test("Swiping down before choosing a pack clears the active flow")
  func swipeDismissesActiveFlowOnly() throws {
    let suite = "test.pack.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let manager = StarterPackOnboardingManager(defaults: defaults, observeAuthChanges: false)
    let (window, selection) = try presentedPack()
    manager.activateLanding(flowID: selection.flowID)
    #expect(manager.activeFlowID == selection.flowID)
    window.unauthenticatedStarterPackItem = nil
    window.dismissStarterPackIfOwned(using: manager)
    #expect(manager.activeFlowID == nil)
    #expect(manager.pendingContext == nil)
  }

  @Test("Signup without a pack rejects another window's pending selection")
  func signupWithoutPackRejectsOtherPendingJoin() throws {
    let suite = "test.pack.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let manager = StarterPackOnboardingManager(defaults: defaults, observeAuthChanges: false)
    manager.activateLanding(flowID: UUID())
    manager.setPendingContext(pack)
    confirmation.continueWithoutPack(manager: manager)

    #expect(manager.activeFlowID == nil)
    #expect(manager.pendingContext == nil)
    #expect(!manager.bindPendingJoin(flowID: pack.flowID, accountDID: "did:plc:viewer"))
    let restored = StarterPackOnboardingManager(defaults: defaults, observeAuthChanges: false)
    #expect(restored.pendingContext == nil)
  }

  @Test("An outstanding page in another window cannot override signup without a pack")
  func signupWithoutPackRejectsOtherLatePage() async throws {
    let suite = "test.pack.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let manager = StarterPackOnboardingManager(defaults: defaults, observeAuthChanges: false)
    let signupWindow = StarterPackConfirmation()
    manager.activateLanding(flowID: UUID())
    let page = try await start(pack, manager: manager)
    signupWindow.continueWithoutPack(manager: manager)
    await page.complete()

    #expect(confirmation.task == nil)
    #expect(manager.activeFlowID == nil)
    #expect(manager.pendingContext == nil)
    #expect(!manager.bindPendingJoin(flowID: pack.flowID, accountDID: "did:plc:viewer"))
  }

  @Test("A landing sheet cannot replace or dismiss a join bound to its account")
  func boundJoinSurvivesLandingChanges() throws {
    let suite = "test.pack.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let manager = StarterPackOnboardingManager(defaults: defaults, observeAuthChanges: false)
    let (window, selection) = try presentedPack()
    let viewer = "did:plc:viewer"
    manager.setPendingContext(selection)
    try #require(manager.bindPendingJoin(flowID: selection.flowID, accountDID: viewer))
    manager.activateLanding(flowID: pack.flowID)
    confirmation.continueWithoutPack(manager: manager)
    window.dismissStarterPackIfOwned(using: manager)
    #expect(manager.pendingJoin(flowID: selection.flowID, viewer: viewer, signupReady: true) == selection)
  }

  private func presentedPack() throws -> (SceneWindowState, StarterPackPendingContext) {
    let window = SceneWindowState(
      coordinator: SceneRouteCoordinator(),
      feedActivity: SceneFeedActivityRegistration(register: { _, _ in }, update: { _, _ in }, unregister: { _ in })
    )
    let item = SceneStarterPackLandingItem(uri: try ATProtocolURI(uriString: pack.uri))
    window.pendingLaunchURL = URL(string: "https://bsky.app/start/did:plc:creator/pack")
    window.presentStarterPack(item)
    return (window, StarterPackPendingContext(flowID: item.flowID, uri: pack.uri, cid: "earlier"))
  }

  private struct DeferredPage {
    let task: Task<Void, Never>
    let response: CheckedContinuation<Bool, Never>

    func complete(success: Bool = true) async {
      response.resume(returning: success)
      await task.value
    }
  }

  // Hold the page until the test has changed the UI's intent. It deliberately ignores cancellation.
  private func start(
    _ selection: StarterPackPendingContext, manager: StarterPackOnboardingManager
  ) async throws -> DeferredPage {
    try #require(confirmation.task == nil)
    let response: CheckedContinuation<Bool, Never> = await withCheckedContinuation { started in
      confirmation.start(flowID: selection.flowID, manager: manager) {
        await withCheckedContinuation { started.resume(returning: $0) }
      } onConfirmed: {
        manager.setPendingContext(selection)
      }
    }
    return DeferredPage(task: try #require(confirmation.task), response: response)
  }
}
