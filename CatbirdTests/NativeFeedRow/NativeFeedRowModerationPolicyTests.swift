#if os(iOS)
import Foundation
import Petrel
import SwiftUI
import Testing
import UIKit
@testable import Catbird

/// A moderation policy change only re-filters the feed's posts (`FeedModel`); a post that stays
  /// in the feed but gains or loses a label must gain or lose its gate, in the cell it already has.
@Suite("Native feed rows follow the moderation policy", .serialized)
@MainActor
struct NativeFeedRowModerationPolicyTests {
  private typealias Fixtures = ModerationStateFixtures

    @Test("A policy change puts a gate on a post and takes it off again, in the same cell")
  func policyChangeReclassifiesVisibleRows() async throws {
    let harness = try ModerationStateHarness()
    defer { harness.tearDown() }
    let account = try await harness.makeAccount(did: Fixtures.uniqueDID("nativerowpolicy"))
    let appState = account.appState
    let labeler = Fixtures.customLabelerDID
    account.server.publishLabeler(did: labeler)
    // Not subscribed to the labeler: its content-blurring label is ignored.
    try await Self.serverSubscribes(to: [], account: account)

    let post = try Self.cachedPost(labeledBy: labeler)

    let host = try NativeFeedRowControllerHost(appState: appState, posts: [post])
    defer { host.tearDown() }
    await host.controller.performUpdate()
      let cell = try #require(try await host.waitForPostCell(NativeFeedPostCell.self))
      #expect(!Self.isGated(cell))

      // Subscribing makes the label blur the post's content.
    try await Self.serverSubscribes(to: [labeler], account: account)
      let gated = try await host.waitForPostCell(NativeFeedPostCell.self, where: Self.isGated)
      #expect(gated === cell)

      // And the gate goes once the label no longer applies.
    try await Self.serverSubscribes(to: [], account: account)
      let shown = try await host.waitForPostCell(NativeFeedPostCell.self, where: { !Self.isGated($0) })
      #expect(shown === cell)
      #expect(cell.textViewForTesting.isHidden == false)
  }

  /// The feed skips the updates it is asked for while the app is in the background. A policy
  /// change landing then (a preferences read that finishes after the app left the foreground)
  /// must still reach the rows on screen when the app returns, with no further update to carry it.
    @Test("A policy change while the app is in the background reaches the row on return")
  func backgroundPolicyChangeAppliesOnForeground() async throws {
    let harness = try ModerationStateHarness()
    defer { harness.tearDown() }
    let account = try await harness.makeAccount(did: Fixtures.uniqueDID("nativerowbackground"))
    let appState = account.appState
    let labeler = Fixtures.customLabelerDID
    account.server.publishLabeler(did: labeler)
    try await Self.serverSubscribes(to: [], account: account)

    let post = try Self.cachedPost(labeledBy: labeler)
    let host = try NativeFeedRowControllerHost(appState: appState, posts: [post])
    defer { host.tearDown() }
    await host.controller.performUpdate()
    _ = try await host.waitForPostCell(NativeFeedPostCell.self)

    NotificationCenter.default.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
    try await Self.serverSubscribes(to: [labeler], account: account)
    // The reconfigure the change asked for waits for the foreground.
    try await Task.sleep(for: .milliseconds(300))
    host.window.layoutIfNeeded()
      let waiting = host.controller.collectionView.cellForItem(at: IndexPath(item: 0, section: 0))
      #expect((waiting as? NativeFeedPostCell).map(Self.isGated) == false)

    NotificationCenter.default.post(name: UIApplication.willEnterForegroundNotification, object: nil)
      _ = try await host.waitForPostCell(NativeFeedPostCell.self, where: Self.isGated)
  }

  // MARK: - Helpers

  /// The server changes the account's labeler subscriptions and the app reads them through the
  /// forced preferences refresh, which always reads the server.
  private static func serverSubscribes(to labelers: [String], account: ModerationStateAccount) async throws {
    account.server.setPreferences(adultContentEnabled: false, labelerDIDs: labelers)
    try await account.appState.preferencesManager.fetchPreferences(forceRefresh: true)
    await account.appState.awaitModerationDefinitionsLoad()
  }

  private static func cachedPost(labeledBy labeler: String) throws -> CachedFeedViewPost {
    let json = ["post": ModerationStatePosts.json(labeled: Fixtures.customLabelValue, source: labeler, slug: "nativerow")]
    let item = try JSONDecoder().decode(
      AppBskyFeedDefs.FeedViewPost.self, from: JSONSerialization.data(withJSONObject: json))
    return try #require(CachedFeedViewPost(from: item, feedType: "timeline"))
  }

    /// Whether the cell shows the bar that conceals the post, and not its words.
    private static func isGated(_ cell: NativeFeedPostCell) -> Bool {
      cell.leafIDsForTesting.contains { $0.slot == .gate } && cell.textViewForTesting.isHidden
  }
}
#endif
