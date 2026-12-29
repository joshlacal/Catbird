//
//  FeedQuickSwitcherTests.swift
//  CatbirdTests
//

import CoreGraphics
import Foundation
import Petrel
import SwiftUI
import Testing

@testable import Catbird

#if os(iOS)
  import UIKit
#endif

@MainActor
@Suite("Quick A<->B Custom Feed Switcher & Frame-1 Scroll Lock", .serialized)
struct FeedQuickSwitcherTests {
  private static func makeFeedURI(_ rkey: String) throws -> ATProtocolURI {
    try ATProtocolURI(uriString: "at://did:plc:feedcreator/app.bsky.feed.generator/\(rkey)")
  }

  private static func makeIsolatedDefaults() -> (UserDefaults, String) {
    let suite = "blue.catbird.tests.quick-switcher.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    return (defaults, suite)
  }

  // MARK: - FeedStateStore previousFeedDescriptor Persistence & A↔B Swap

  @Test("Persists previousFeedDescriptor on active feed change and swaps A<->B repeatedly")
  func persistsPreviousFeedAndSwapsAB() throws {
    let (defaults, suite) = Self.makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    let accountDID = "did:plc:switcheraccount"
    let feedA = FeedDescriptor(feedType: .timeline, displayName: "Following")
    let feedB = FeedDescriptor(feedType: .feed(try Self.makeFeedURI("discover")), displayName: "Discover")
    let feedC = FeedDescriptor(feedType: .feed(try Self.makeFeedURI("science")), displayName: "Science")

    let store = FeedStateStore(quickSwitcher: FeedQuickSwitcherState(defaults: defaults))
    store.quickSwitcher.recordActiveFeed(feedA, accountDID: accountDID)
    #expect(store.quickSwitcher.activeFeedDescriptor == feedA)
    #expect(store.quickSwitcher.previousFeedDescriptor == nil)
    #expect(!store.quickSwitcher.canSwapToPreviousFeed(accountDID: accountDID))

    // Updating the same feed's display name must not overwrite previousFeedDescriptor.
    store.quickSwitcher.recordActiveFeed(
      FeedDescriptor(feedType: .timeline, displayName: "Timeline"), accountDID: accountDID)
    #expect(store.quickSwitcher.previousFeedDescriptor == nil)
    #expect(store.quickSwitcher.activeFeedDescriptor?.displayName == "Timeline")

    // Switching to Feed B persists Feed A as previousFeedDescriptor.
    store.quickSwitcher.recordActiveFeed(feedB, accountDID: accountDID)
    #expect(store.quickSwitcher.activeFeedDescriptor == feedB)
    #expect(store.quickSwitcher.previousFeedDescriptor?.feedType == feedA.feedType)
    #expect(store.quickSwitcher.canSwapToPreviousFeed(accountDID: accountDID))

    // A fresh FeedStateStore instance reloads persisted previousFeedDescriptor from UserDefaults.
    let reloadedStore = FeedStateStore(quickSwitcher: FeedQuickSwitcherState(defaults: defaults))
    reloadedStore.quickSwitcher.recordActiveFeed(feedB, accountDID: accountDID)
    #expect(reloadedStore.quickSwitcher.previousFeedDescriptor?.feedType == feedA.feedType)

    // Swap B -> A.
    let swappedToA = reloadedStore.swapToPreviousFeed(accountDID: accountDID)
    #expect(swappedToA?.feedType == feedA.feedType)
    #expect(reloadedStore.quickSwitcher.activeFeedDescriptor?.feedType == feedA.feedType)
    #expect(reloadedStore.quickSwitcher.previousFeedDescriptor == feedB)

    // Swap A -> B.
    let swappedToB = reloadedStore.swapToPreviousFeed(accountDID: accountDID)
    #expect(swappedToB == feedB)
    #expect(reloadedStore.quickSwitcher.activeFeedDescriptor == feedB)
    #expect(reloadedStore.quickSwitcher.previousFeedDescriptor?.feedType == feedA.feedType)

    // Switching to Feed C makes Feed B the new previousFeedDescriptor.
    reloadedStore.quickSwitcher.recordActiveFeed(feedC, accountDID: accountDID)
    #expect(reloadedStore.quickSwitcher.activeFeedDescriptor == feedC)
    #expect(reloadedStore.quickSwitcher.previousFeedDescriptor == feedB)
  }

  @Test("Isolates previousFeedDescriptor and swap anchors per account")
  func isolatesDescriptorsAndAnchorsPerAccount() throws {
    let (defaults, suite) = Self.makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    let account1 = "did:plc:account1"
    let account2 = "did:plc:account2"
    let discover = FetchType.feed(try Self.makeFeedURI("whats-hot"))

    let store = FeedStateStore(quickSwitcher: FeedQuickSwitcherState(defaults: defaults))
    store.recordActiveFeed(.timeline, displayName: "Following", accountDID: account1)
    store.recordActiveFeed(discover, displayName: "Discover", accountDID: account1)
    store.storeSwapAnchor(
      FeedSwapScrollAnchor(
        topVisibleItemURI: "at://did:plc:author/app.bsky.feed.post/p1",
        topCellPixelOffsetFromSafeArea: -22.5
      ),
      for: .timeline,
      accountDID: account1
    )

    #expect(store.previousFeed(for: account1)?.feedType == .timeline)
    #expect(store.previousFeed(for: account2) == nil)
    #expect(store.consumeSwapAnchor(for: .timeline, accountDID: account2) == nil)

    store.recordActiveFeed(.timeline, displayName: "Following", accountDID: account2)
    #expect(store.quickSwitcher.previousFeedDescriptor == nil)
    #expect(store.swapToPreviousFeed(accountDID: account2) == nil)

    let consumed = store.consumeSwapAnchor(for: .timeline, accountDID: account1)
    #expect(consumed?.topVisibleItemURI == "at://did:plc:author/app.bsky.feed.post/p1")
    #expect(consumed?.topCellPixelOffsetFromSafeArea == -22.5)
    #expect(store.consumeSwapAnchor(for: .timeline, accountDID: account1) == nil)
  }

  // MARK: - Horizontal Flick / Scrub-Release Gesture Tests

  @Test("Horizontal scrub fires selection tick once on threshold crossing and swaps on release")
  func scrubThresholdCrossFiresTickOnceAndSwaps() {
    var logic = FeedSwitcherScrubGestureLogic()

    let below = logic.update(translation: CGPoint(x: 12, y: 1), canSwap: true)
    #expect(!below.didCrossThreshold)
    #expect(!below.isArmed)
    #expect(below.visualOffsetX > 0)

    let crossed = logic.update(translation: CGPoint(x: 26, y: 2), canSwap: true)
    #expect(crossed.didCrossThreshold, "Selection tick must fire when crossing threshold")
    #expect(crossed.isArmed)

    let held = logic.update(translation: CGPoint(x: 34, y: 2), canSwap: true)
    #expect(!held.didCrossThreshold, "Selection tick must not repeat while held past threshold")
    #expect(held.isArmed)

    let outcome = logic.finish(translation: CGPoint(x: 34, y: 2), velocity: CGPoint(x: 40, y: 0), canSwap: true)
    #expect(outcome.shouldSwap)
    #expect(!outcome.shouldFireSelectionTick, "Tick already fired on threshold cross")
  }

  @Test("Scrubbing back under hysteresis threshold cancels swap cleanly; fast horizontal flick swaps with tick")
  func hysteresisCancelAndFastFlick() {
    var logic = FeedSwitcherScrubGestureLogic()

    _ = logic.update(translation: CGPoint(x: 28, y: 0), canSwap: true)
    #expect(logic.isArmed)

    let backedOut = logic.update(translation: CGPoint(x: 8, y: 0), canSwap: true)
    #expect(!backedOut.isArmed)
    let cancelledOutcome = logic.finish(translation: CGPoint(x: 8, y: 0), velocity: .zero, canSwap: true)
    #expect(!cancelledOutcome.shouldSwap)

    // Brisk horizontal flick below scrub distance threshold triggers swap + selection tick.
    let flickOutcome = logic.finish(
      translation: CGPoint(x: -14, y: 2),
      velocity: CGPoint(x: -360, y: 10),
      canSwap: true
    )
    #expect(flickOutcome.shouldSwap)
    #expect(flickOutcome.shouldFireSelectionTick)

    // Reduce Motion keeps visual nudge at zero while preserving threshold crossing.
    let reduceMotionUpdate = logic.update(translation: CGPoint(x: 25, y: 0), canSwap: true, reduceMotion: true)
    #expect(reduceMotionUpdate.isArmed)
    #expect(reduceMotionUpdate.visualOffsetX == 0)

    // Without a previous feed, gesture never arms or swaps.
    let disabled = logic.update(translation: CGPoint(x: 40, y: 0), canSwap: false)
    #expect(!disabled.isArmed)
    #expect(!disabled.didCrossThreshold)
    let disabledFinish = logic.finish(
      translation: CGPoint(x: 40, y: 0),
      velocity: CGPoint(x: 500, y: 0),
      canSwap: false
    )
    #expect(!disabledFinish.shouldSwap)
  }

  // MARK: - Anchor Offset Math & Live UIKit Frame-1 Lock Tests

  @Test("Resolves exact contentOffset.y from topVisibleItemURI frame and safe-area pixel offset")
  func resolvesExactContentOffsetFromSafeArea() {
    let viewport = FeedSwapScrollAnchor.ViewportMetrics(
      adjustedContentInsetTop: 96,
      adjustedContentInsetBottom: 34,
      contentHeight: 2400,
      boundsHeight: 800
    )
    let restored = FeedSwapScrollAnchor.resolvedContentOffsetY(
      itemFrame: CGRect(x: 0, y: 640, width: 390, height: 140),
      offsetFromSafeArea: -18.5,
      isAtTop: false,
      viewport: viewport
    )
    #expect(abs(restored - 562.5) < 0.001)

    let atTop = FeedSwapScrollAnchor.resolvedContentOffsetY(
      itemFrame: CGRect(x: 0, y: 0, width: 390, height: 140),
      offsetFromSafeArea: 0,
      isAtTop: true,
      viewport: viewport
    )
    #expect(atTop == -96)
  }

  #if os(iOS) && !targetEnvironment(macCatalyst)
    @Test("FeedSwitcherQuickSwapControl keeps >=44pt hit target, tap opens drawer, and custom action swaps")
    func quickSwapControlPreservesTapAndAccessibility() {
      var openedDrawerCount = 0
      var quickSwapCount = 0
      let control = FeedSwitcherQuickSwapControl(
        onOpenDrawer: { openedDrawerCount += 1 },
        onQuickSwap: { quickSwapCount += 1 }
      )

      #expect(control.intrinsicContentSize.width >= ControlHeight.minHitTarget)
      #expect(control.intrinsicContentSize.height >= ControlHeight.minHitTarget)
      #expect(control.accessibilityLabel == "Feed selector")
      #expect(!control.canSwap)

      control.sendActions(for: .touchUpInside)
      #expect(openedDrawerCount == 1)
      #expect(quickSwapCount == 0)

      control.previousFeedName = "Discover"
      #expect(control.canSwap)
      #expect(control.accessibilityCustomActions?.count == 1)
    }

    @Test("Warm A<->B feed swap captures anchor tuple and restores contentOffset synchronously before frame 1")
    func warmSwapRestoresAnchorSynchronously() async throws {
      let harness = try await WarmSwapFeedHarness(feedBURI: try Self.makeFeedURI("warm-b"))
      defer { harness.tearDown() }

      await harness.controller.performUpdate()
      harness.controller.collectionView.layoutIfNeeded()

      let targetRowA = try #require(
        harness.controller.collectionView.layoutAttributesForItem(at: IndexPath(item: 6, section: 0))
      )
      let expectedOffsetA =
        targetRowA.frame.minY + 14 - harness.controller.collectionView.adjustedContentInset.top
      harness.controller.collectionView.contentOffset.y = expectedOffsetA
      harness.controller.collectionView.layoutIfNeeded()

      let capturedA = try #require(harness.controller.captureSwapAnchorForCurrentFeed())
      #expect(capturedA.topVisibleItemURI == harness.stateA.posts[6].postURIString)
      #expect(abs(capturedA.topCellPixelOffsetFromSafeArea - (-14)) < 2)

      harness.controller.updateStateManager(harness.stateB, viewportState: harness.viewportB)
      #expect(harness.controller.stateManager === harness.stateB)
      #expect(harness.controller.collectionView.numberOfItems(inSection: 0) == harness.stateB.posts.count + 1)

      harness.controller.updateStateManager(harness.stateA, viewportState: harness.viewportA)
      #expect(harness.controller.stateManager === harness.stateA)
      let restoredRowA = try #require(
        harness.controller.collectionView.layoutAttributesForItem(at: IndexPath(item: 6, section: 0))
      )
      let visibleDelta =
        restoredRowA.frame.minY
        - harness.controller.collectionView.contentOffset.y
        - harness.controller.collectionView.adjustedContentInset.top
        - capturedA.topCellPixelOffsetFromSafeArea
      #expect(abs(visibleDelta) < 2.0, "Frame-1 offset after A<->B swap must match saved anchor without a jump")
    }
  #endif
}

#if os(iOS) && !targetEnvironment(macCatalyst)
  @MainActor
  private final class WarmSwapFeedHarness {
    let appState: AppState
    let stateA: FeedStateManager
    let stateB: FeedStateManager
    let viewportA = FeedViewportState()
    let viewportB = FeedViewportState()
    let controller: FeedCollectionViewControllerIntegrated
    let window: UIWindow

    private struct NoAgePrompt: AgeRegulatoryChecking {
      func preflight() async -> PlatformAgeSignal { .none }
      func requestAgeBand(from viewController: UIViewController) async throws -> AgeBand? { nil }
    }

    init(feedBURI: ATProtocolURI) async throws {
      let client = await ATProtoClient(baseURL: URL(string: "https://quick-switcher.invalid")!)
      let appState = AppState(
        userDID: "did:plc:warmswaptest",
        client: client,
        regulatoryChecker: NoAgePrompt()
      )
      self.appState = appState
      let sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
      let feedBType = FetchType.feed(feedBURI)

      let modelA = FeedModel(feedManager: FeedManager(client: nil, fetchType: .timeline), appState: appState)
      modelA.posts = try Self.makePosts(prefix: "feedA", count: 20)
      let stateA = FeedStateManager(
        appState: appState, feedModel: modelA, feedType: .timeline, initialScenePhase: .active)
      stateA.hasReachedEnd = true
      self.stateA = stateA

      let modelB = FeedModel(feedManager: FeedManager(client: nil, fetchType: feedBType), appState: appState)
      modelB.posts = try Self.makePosts(prefix: "feedB", count: 20)
      let stateB = FeedStateManager(
        appState: appState, feedModel: modelB, feedType: feedBType, initialScenePhase: .active)
      stateB.hasReachedEnd = true
      self.stateB = stateB

      let controller = FeedCollectionViewControllerIntegrated(
        stateManager: stateA,
        viewportState: viewportA,
        sceneContext: sceneContext,
        navigationPath: .constant(CatbirdNavigationPath())
      )
      self.controller = controller

      let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      let window = UIWindow(windowScene: scene)
      window.frame = CGRect(x: 0, y: 0, width: 402, height: 800)
      window.rootViewController = controller
      window.makeKeyAndVisible()
      self.window = window
    }

    func tearDown() {
      window.isHidden = true
      window.rootViewController = nil
      stateA.cleanup()
      stateB.cleanup()
      FeedStateStore.shared.quickSwitcher.clearSwapAnchors(for: appState.userDID)
      appState.cleanup()
    }

    private static func makePosts(prefix: String, count: Int) throws -> [CachedFeedViewPost] {
      let did = try DID(didString: "did:plc:warmswapauthor")
      return try (0..<count).map { index in
        let uri = try ATProtocolURI(uriString: "at://did:plc:warmswapauthor/app.bsky.feed.post/\(prefix)\(index)")
        let post = PublicPostTestFixtures.makePostView(
          uri: uri,
          authorDID: did,
          text: "\(prefix) post \(index) with enough copy to give the row a predictable non-zero height."
        )
        let fvp = AppBskyFeedDefs.FeedViewPost(post: post, reply: nil, reason: nil, feedContext: nil, reqId: nil)
        return try #require(CachedFeedViewPost(from: fvp, feedType: prefix))
      }
    }
  }
#endif
