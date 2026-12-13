import Foundation
import Petrel
import Testing
@testable import Catbird

struct AskCatbirdIntentTests {
  @Test @MainActor func openCopilotCommandDeliversWithoutSwitchingActiveTabAndClearsOnInvalidate() async throws {
    let client = await ATProtoClient(baseURL: URL(string: "https://ask-catbird-intent-test.invalid")!)
    let appState = AppState(userDID: "did:plc:intentuser123", client: client)
    let sceneID = UUID()
    let context = SceneNavigationContext(appState: appState, sceneID: sceneID)
    let coordinator = SceneRouteCoordinator()
    coordinator.register(context)
    coordinator.setActive(sceneID: sceneID, isActive: true)

    var tabSwitches = 0
    context.navigationManager.tabSelection = { _ in tabSwitches += 1 }
    context.navigationManager.updateCurrentTab(2)

    let result = try AskCatbirdIntentRouter.enqueue(
      prompt: "Summarize what I missed",
      attachedURL: nil,
      accountDID: appState.userDID,
      coordinator: coordinator
    )
    #expect(result == .delivered(sceneID: sceneID))
    #expect(tabSwitches == 0)
    #expect(context.navigationManager.currentTabIndex == 2)
    #expect(context.pendingCopilotRoute?.prompt == "Summarize what I missed")
    #expect(context.pendingCopilotRoute?.attachedURL == nil)

    // Consuming clears the pending route.
    let consumed = context.consumePendingCopilotRoute()
    #expect(consumed?.prompt == "Summarize what I missed")
    #expect(context.pendingCopilotRoute == nil)

    // URL intent delivers validated public URL and prompt.
    let articleURL = URL(string: "https://example.com/post")!
    let urlResult = try AskCatbirdIntentRouter.enqueue(
      prompt: "Fact check this",
      attachedURL: articleURL,
      accountDID: appState.userDID,
      coordinator: coordinator
    )
    #expect(urlResult == .delivered(sceneID: sceneID))
    #expect(context.pendingCopilotRoute?.prompt == "Fact check this")
    #expect(context.pendingCopilotRoute?.attachedURL == articleURL)

    // Invalidating scene context clears pendingCopilotRoute on account switch.
    context.invalidate()
    #expect(context.pendingCopilotRoute == nil)
  }

  @Test @MainActor func openCopilotQueuesWhenInactiveAndRejectsSSRFOrSignedOut() async throws {
    let coordinator = SceneRouteCoordinator()

    // Signed out throws IntentError.notSignedIn.
    do {
      _ = try AskCatbirdIntentRouter.enqueue(prompt: "Hi", attachedURL: nil, accountDID: nil, coordinator: coordinator)
      Issue.record("Expected IntentError.notSignedIn")
    } catch let error as IntentError {
      if case .notSignedIn = error {
        // Expected
      } else {
        Issue.record("Expected .notSignedIn, got \(error)")
      }
    }

    // SSRF URLs are rejected before enqueuing.
    for blocked in [URL(string: "http://127.0.0.1/secret")!, URL(string: "http://169.254.169.254/latest")!] {
      do {
        _ = try AskCatbirdIntentRouter.enqueue(
          prompt: "Read this",
          attachedURL: blocked,
          accountDID: "did:plc:intentuser123",
          coordinator: coordinator
        )
        Issue.record("Expected SSRF rejection for \(blocked)")
      } catch let error as IntentError {
        if case .invalidParameter = error {
          // Expected
        } else {
          Issue.record("Expected .invalidParameter, got \(error)")
        }
      }
    }
    #expect(coordinator.pendingRequestCount == 0)

    // Cold-launch enqueue queues until scene activates.
    let queued = try AskCatbirdIntentRouter.enqueue(
      prompt: "What is trending?",
      attachedURL: nil,
      accountDID: "did:plc:intentuser123",
      coordinator: coordinator
    )
    #expect(queued == .queued)
    #expect(coordinator.pendingRequestCount == 1)

    let client = await ATProtoClient(baseURL: URL(string: "https://ask-catbird-intent-test.invalid")!)
    let appState = AppState(userDID: "did:plc:intentuser123", client: client)
    let sceneID = UUID()
    let context = SceneNavigationContext(appState: appState, sceneID: sceneID)
    coordinator.register(context)
    coordinator.setActive(sceneID: sceneID, isActive: true)

    #expect(coordinator.pendingRequestCount == 0)
    #expect(context.pendingCopilotRoute?.prompt == "What is trending?")
  }

  @Test func standaloneIntentsOpenAppWhenRunAndCatbirdShortcutsRemainsAtTenCap() {
    if #available(iOS 26.0, macOS 26.0, *) {
      #expect(AskCatbirdIntent.openAppWhenRun == true)
      #expect(AskCatbirdAboutURLIntent.openAppWhenRun == true)
    }
    if #available(iOS 18.0, *) {
      #expect(CatbirdShortcuts.appShortcuts.count == 10)
    }
  }

  @Test @MainActor func askCatbirdSettingsExposesLastFeedVisitDate() {
    let suiteName = "AskCatbirdSettingsVisitTest.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let settings = AskCatbirdSettings(defaults: defaults)
    let did = "did:plc:visit123"
    #expect(settings.lastFeedVisitDate(for: did) == nil)
    #expect(settings.lastFeedVisitDate(for: "") == nil)
    let recorded = Date(timeIntervalSince1970: 1_750_000_000)
    settings.recordFeedVisit(for: did, at: recorded)
    #expect(settings.lastFeedVisitDate(for: did) == recorded)
  }

  @Test @MainActor func openCopilotDefersWhileAppLockedAndDeliversAfterUnlock() async throws {
    let client = await ATProtoClient(baseURL: URL(string: "https://ask-catbird-intent-test.invalid")!)
    let appState = AppState(userDID: "did:plc:lockeduser123", client: client)
    let sceneID = UUID()
    let context = SceneNavigationContext(appState: appState, sceneID: sceneID)
    let coordinator = SceneRouteCoordinator()
    coordinator.register(context)
    coordinator.setActive(sceneID: sceneID, isActive: true)

    let result = try AskCatbirdIntentRouter.enqueue(
      prompt: "Summarize while locked",
      attachedURL: nil,
      accountDID: appState.userDID,
      coordinator: coordinator,
      isAppLocked: true
    )
    #expect(result == .queued)
    #expect(coordinator.pendingRequestCount == 1)
    #expect(context.pendingCopilotRoute == nil)

    coordinator.setDeliveryPaused(false)
    #expect(coordinator.pendingRequestCount == 0)
    #expect(context.pendingCopilotRoute?.prompt == "Summarize while locked")
  }
}
