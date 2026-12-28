import Foundation
@testable import Petrel
import SwiftData
import Testing
#if canImport(UIKit)
import UIKit
#endif

@testable import Catbird

/// Verifies that `AppState.refreshAfterAccountSwitch()` moves chat conversation loading off the
/// account-switch critical path so `isTransitioningAccounts` clears and `runPostSwitchRefreshWork()`
/// begins without waiting for `chat.bsky.convo.listConvos`, while suspension cancels and drains the
/// background chat refresh cleanly.
@Suite("AppState switch refresh sequencing", .serialized)
@MainActor
struct AppStateSwitchRefreshTests {
  @Test("refreshAfterAccountSwitch clears transition state and starts post-switch work while chat load is pending")
  func refreshAfterAccountSwitchDoesNotBlockOnChatLoad() async throws {
    let harness = try SwitchRefreshHarness()
    defer { harness.tearDown() }

    let did = SwitchRefreshHarness.uniqueDID("switchchat")
    let account = try await harness.makeAccount(did: did)
    let server = account.server
    let state = account.appState

    try server.setListConvosPayload(userDID: did, unreadCount: 2)
    let listConvosHeld = server.holdNextRequest(for: "/xrpc/chat.bsky.convo.listConvos")

    await state.refreshAfterAccountSwitch()

    // Transition overlay must already be cleared even while chat.bsky.convo.listConvos is held.
    #expect(!state.isTransitioningAccounts)
    #expect(state.chatUnreadCount == 0)

    // Both runPostSwitchRefreshWork (getPreferences) and the deferred chat load (listConvos)
    // should start concurrently in the background while listConvos is still pending.
    try await waitForHold(listConvosHeld)
    for _ in 0..<200 where server.requestCount(suffix: "app.bsky.actor.getPreferences") == 0 {
      try await Task.sleep(for: .milliseconds(10))
    }

    #expect(server.requestCount(suffix: "app.bsky.actor.getPreferences") >= 1)
    #expect(server.requestCount(suffix: "chat.bsky.convo.listConvos") == 1)
    #expect(!state.isTransitioningAccounts)
    #expect(state.chatUnreadCount == 0)

    // Releasing the chat response completes the background task and updates the unread badge.
    server.releaseListConvos()

    for _ in 0..<200 where state.chatUnreadCount != 2 {
      try await Task.sleep(for: .milliseconds(10))
    }

    #expect(state.chatUnreadCount == 2)
  }

  @Test("suspendForAccountSwitch cancels an in-flight background chat refresh and discards unread updates")
  func suspendForAccountSwitchCancelsPendingChatRefresh() async throws {
    let harness = try SwitchRefreshHarness()
    defer { harness.tearDown() }

    let did = SwitchRefreshHarness.uniqueDID("switchcancel")
    let account = try await harness.makeAccount(did: did)
    let server = account.server
    let state = account.appState

    try server.setListConvosPayload(userDID: did, unreadCount: 3)
    let listConvosHeld = server.holdNextRequest(for: "/xrpc/chat.bsky.convo.listConvos")

    await state.refreshAfterAccountSwitch()
    #expect(!state.isTransitioningAccounts)

    // Wait for the deferred chat load to reach the stub server and be held before suspending.
    try await waitForHold(listConvosHeld)
    #expect(server.requestCount(suffix: "chat.bsky.convo.listConvos") == 1)

    // Suspending the account must cancel the background chat task so drain finishes well under
    // AccountServiceWork's 2-second drain timeout.
    let started = ContinuousClock.now
    try await state.suspendForAccountSwitch()
    let elapsed = ContinuousClock.now - started

    #expect(state.isAccountSwitchSuspended)
    #expect(elapsed < .seconds(2), "suspendForAccountSwitch waited \(elapsed) for held listConvos")
    #expect(server.cancelledListConvosCount >= 1)

    // Releasing any late server work must not mutate the suspended account's unread badge.
    server.releaseListConvos()
    try await Task.sleep(for: .milliseconds(50))
    #expect(state.chatUnreadCount == 0)
  }

  @Test("refreshAfterAccountSwitch clears caches before clearing transition state")
  func refreshAfterAccountSwitchClearsCachesBeforeClearingTransition() async throws {
    let harness = try SwitchRefreshHarness()
    defer { harness.tearDown() }

    let did = SwitchRefreshHarness.uniqueDID("switchcaches")
    let account = try await harness.makeAccount(did: did)
    let state = account.appState
    let postURI = "at://\(did)/app.bsky.feed.post/1"

    await state.storePrefetchedFeed([], cursor: "stale-cursor", for: .timeline)
    await state.postShadowManager.setLiked(postUri: postURI, isLiked: true)
    #expect(await state.getPrefetchedFeed(.timeline) != nil)
    #expect(state.postShadowManager.getShadow(forUri: postURI) != nil)

    await state.refreshAfterAccountSwitch()

    #expect(!state.isTransitioningAccounts)
    #expect(await state.getPrefetchedFeed(.timeline) == nil)
    #expect(state.postShadowManager.getShadow(forUri: postURI) == nil)
  }

  @Test("refreshPreferencesAfterAccountSwitch starts activity subscriptions concurrently with getPreferences")
  func refreshPreferencesStartsSubscriptionsConcurrently() async throws {
    let harness = try SwitchRefreshHarness()
    defer { harness.tearDown() }

    let did = SwitchRefreshHarness.uniqueDID("switchsubs")
    let account = try await harness.makeAccount(did: did)
    let server = account.server
    let state = account.appState

    let prefsHeld = server.holdNextRequest(for: "/xrpc/app.bsky.actor.getPreferences")
    await state.refreshAfterAccountSwitch()

    try await waitForHold(prefsHeld)
    for _ in 0..<200 where !state.activitySubscriptionService.hasLoaded {
      try await Task.sleep(for: .milliseconds(10))
    }

    #expect(server.requestCount(suffix: "app.bsky.actor.getPreferences") >= 1)
    #expect(server.requestCount(suffix: "app.bsky.notification.listActivitySubscriptions") >= 1)
    #expect(state.activitySubscriptionService.hasLoaded)

    server.releaseGetPreferences()
  }

  @Test("refreshPreferencesAfterAccountSwitch still refreshes activity subscriptions when getPreferences fails")
  func refreshPreferencesRefreshesSubscriptionsWhenPreferencesFail() async throws {
    let harness = try SwitchRefreshHarness()
    defer { harness.tearDown() }

    let did = SwitchRefreshHarness.uniqueDID("switchsubsfail")
    let account = try await harness.makeAccount(did: did)
    let server = account.server
    let state = account.appState

    server.setFailGetPreferences(true)
    await state.refreshAfterAccountSwitch()

    for _ in 0..<200
    where server.requestCount(suffix: "app.bsky.actor.getPreferences") == 0
      || !state.activitySubscriptionService.hasLoaded
    {
      try await Task.sleep(for: .milliseconds(10))
    }

    #expect(server.requestCount(suffix: "app.bsky.actor.getPreferences") >= 1)
    #expect(server.requestCount(suffix: "app.bsky.notification.listActivitySubscriptions") >= 1)
    #expect(state.activitySubscriptionService.hasLoaded)
  }

  @Test("suspendForAccountSwitch cancels held preferences and activity subscriptions cleanly")
  func suspendForAccountSwitchCancelsHeldPreferencesAndSubscriptions() async throws {
    let harness = try SwitchRefreshHarness()
    defer { harness.tearDown() }

    let did = SwitchRefreshHarness.uniqueDID("switchsubscancel")
    let account = try await harness.makeAccount(did: did)
    let server = account.server
    let state = account.appState

    let prefsHeld = server.holdNextRequest(for: "/xrpc/app.bsky.actor.getPreferences")
    let subsHeld = server.holdNextRequest(for: "/xrpc/app.bsky.notification.listActivitySubscriptions")
    await state.refreshAfterAccountSwitch()

    try await waitForHold(prefsHeld, subsHeld)

    let started = ContinuousClock.now
    try await state.suspendForAccountSwitch()
    let elapsed = ContinuousClock.now - started

    #expect(state.isAccountSwitchSuspended)
    #expect(elapsed < .seconds(2), "suspendForAccountSwitch waited \(elapsed) for held switch work")
    #expect(server.cancelledCount(for: "/xrpc/app.bsky.actor.getPreferences") >= 1)
    #expect(server.cancelledCount(for: "/xrpc/app.bsky.notification.listActivitySubscriptions") >= 1)

    server.releaseAllHeldRequests()
    try await Task.sleep(for: .milliseconds(50))
    #expect(!state.activitySubscriptionService.hasLoaded)
  }

  private func waitForHold(
    _ streams: AsyncStream<Void>...,
    timeout: Duration = .seconds(2),
    sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    let outcome = await withTaskGroup(of: Bool?.self) { group -> Bool? in
      for stream in streams {
        group.addTask {
          var iterator = stream.makeAsyncIterator()
          return await iterator.next() != nil
        }
      }
      group.addTask {
        try? await Task.sleep(for: timeout)
        return nil
      }

      var remaining = streams.count
      while remaining > 0, let result = await group.next() {
        guard result == true else {
          group.cancelAll()
          return result
        }
        remaining -= 1
      }
      group.cancelAll()
      return true
    }

    let message: Comment =
      outcome == nil
      ? "Timed out waiting for held request(s) after \(timeout)"
      : "Hold stream finished before request was held"
    try #require(outcome == true, message, sourceLocation: sourceLocation)
  }
}
