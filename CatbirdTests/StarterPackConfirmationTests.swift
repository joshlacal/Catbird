import Foundation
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
    confirmation.abandon(flowID: pack.flowID, manager: manager)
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
    confirmation.abandon(flowID: pack.flowID, manager: manager)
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
