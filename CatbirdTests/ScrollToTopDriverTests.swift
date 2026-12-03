#if os(iOS)
import Foundation
import Petrel
import SwiftUI
import Testing
import UIKit
import XCTest
@testable import Catbird

/// The feed's list layout starts every row at a 44pt estimate and learns the real height when the
/// row is first displayed. These tests use the same layout with rows that are really 300pt tall.
@MainActor
final class ScrollToTopDriverTests: XCTestCase {
  final class TallCell: UICollectionViewListCell {
    override func preferredLayoutAttributesFitting(
      _ layoutAttributes: UICollectionViewLayoutAttributes
    ) -> UICollectionViewLayoutAttributes {
      let attributes = layoutAttributes
      attributes.size.height = 300
      return attributes
    }
  }

  @MainActor
  final class Fixture: NSObject, UICollectionViewDelegate {
    let window: UIWindow
    let controller = UIViewController()
    let collection: UICollectionView
    var source: UICollectionViewDiffableDataSource<Int, Int>!
    var onScrollingAnimationEnd: (() -> Void)?

    init(topInset: CGFloat = 100) throws {
      let scene = try XCTUnwrap(
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      window = UIWindow(windowScene: scene)
      window.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
      var configuration = UICollectionLayoutListConfiguration(appearance: .plain)
      configuration.showsSeparators = false
      collection = UICollectionView(
        frame: window.bounds,
        collectionViewLayout: UICollectionViewCompositionalLayout.list(using: configuration))
      collection.contentInsetAdjustmentBehavior = .never
      collection.contentInset = UIEdgeInsets(top: topInset, left: 0, bottom: 20, right: 0)
      super.init()
      collection.delegate = self
      controller.view.addSubview(collection)
      window.rootViewController = controller
      window.isHidden = false
      let registration = UICollectionView.CellRegistration<TallCell, Int> { _, _, _ in }
      source = UICollectionViewDiffableDataSource(collectionView: collection) { collection, index, item in
        collection.dequeueConfiguredReusableCell(using: registration, for: index, item: item)
      }
    }

    func apply(count: Int) async {
      var snapshot = NSDiffableDataSourceSnapshot<Int, Int>()
      snapshot.appendSections([0])
      snapshot.appendItems(Array(0..<count))
      await withCheckedContinuation { continuation in
        source.apply(snapshot, animatingDifferences: false) { continuation.resume() }
      }
      collection.layoutIfNeeded()
    }

    /// Lands deep in the list the way a restored reading position does: the rows above the
    /// viewport have never been displayed, so the layout still holds their estimates.
    func jumpDeep(to item: Int) {
      collection.scrollToItem(at: IndexPath(item: item, section: 0), at: .top, animated: false)
      collection.layoutIfNeeded()
    }

    var distanceFromTop: CGFloat {
      collection.contentOffset.y + collection.adjustedContentInset.top
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
      onScrollingAnimationEnd?()
    }

    func waitForScrollingAnimationEnd(timeout: Duration = .seconds(3)) async {
      let finished = Flag()
      onScrollingAnimationEnd = { finished.value = true }
      let deadline = ContinuousClock.now + timeout
      while !finished.value && ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(20))
      }
      onScrollingAnimationEnd = nil
    }
  }

  @MainActor
  final class Flag { var value = false }

  /// Characterises the UIKit behaviour `ScrollToTopDriver` exists for: one animated
  /// `setContentOffset` to the top ends well short of it, because rows measured on the way grow
  /// and push the content down. If a future UIKit makes this fail, the driver's jump can go.
  func testPlainAnimatedScrollStopsShortOverUnmeasuredRows() async throws {
    let fixture = try Fixture()
    defer { fixture.window.isHidden = true }
    await fixture.apply(count: 300)
    fixture.jumpDeep(to: 200)

    fixture.collection.setContentOffset(
      CGPoint(x: 0, y: -fixture.collection.adjustedContentInset.top), animated: true)
    await fixture.waitForScrollingAnimationEnd()
    fixture.collection.layoutIfNeeded()

    XCTAssertGreaterThan(fixture.distanceFromTop, 300,
      "a plain animated scroll now reaches the top over unmeasured rows; ScrollToTopDriver may no longer need to jump")
  }

  func testDriverReachesTheTopOverUnmeasuredRows() async throws {
    let fixture = try Fixture()
    defer { fixture.window.isHidden = true }
    await fixture.apply(count: 300)
    fixture.jumpDeep(to: 200)
    let driver = ScrollToTopDriver()
    fixture.onScrollingAnimationEnd = { driver.scrollingAnimationDidEnd() }

    driver.start(in: fixture.collection)
    XCTAssertTrue(driver.isActive)
    try await waitUntilIdle(driver)

    XCTAssertEqual(fixture.distanceFromTop, 0, accuracy: 0.5)
    XCTAssertEqual(fixture.collection.indexPathsForVisibleItems.min(), IndexPath(item: 0, section: 0))
  }

  func testDriverAnimatesAShortDistanceWithoutJumping() async throws {
    let fixture = try Fixture()
    defer { fixture.window.isHidden = true }
    await fixture.apply(count: 300)
    // 500pt is under the jump threshold for a 700pt viewport.
    fixture.collection.contentOffset.y = 400
    fixture.collection.layoutIfNeeded()
    let driver = ScrollToTopDriver()
    fixture.onScrollingAnimationEnd = { driver.scrollingAnimationDidEnd() }

    driver.start(in: fixture.collection)
    XCTAssertEqual(fixture.distanceFromTop, 500, accuracy: 1, "a short scroll must start where it was")
    try await waitUntilIdle(driver)

    XCTAssertEqual(fixture.distanceFromTop, 0, accuracy: 0.5)
  }

  func testDriverStillFinishesWhenUIKitNeverReportsTheAnimationEnd() async throws {
    let fixture = try Fixture()
    defer { fixture.window.isHidden = true }
    await fixture.apply(count: 300)
    fixture.jumpDeep(to: 200)
    let driver = ScrollToTopDriver()

    // No delegate forwarding: only the driver's own timeout can move it along.
    driver.start(in: fixture.collection)
    try await waitUntilIdle(driver)

    XCTAssertEqual(fixture.distanceFromTop, 0, accuracy: 0.5)
  }

  func testCancelLeavesTheScrollViewToThePerson() async throws {
    let fixture = try Fixture()
    defer { fixture.window.isHidden = true }
    await fixture.apply(count: 300)
    fixture.jumpDeep(to: 200)
    let driver = ScrollToTopDriver()

    driver.start(in: fixture.collection)
    driver.cancel()
    fixture.collection.setContentOffset(CGPoint(x: 0, y: 900), animated: false)
    try await Task.sleep(for: ScrollToTopDriver.passTimeout + .milliseconds(300))

    XCTAssertFalse(driver.isActive)
    XCTAssertEqual(fixture.collection.contentOffset.y, 900, accuracy: 0.5)
  }

  func testReturnOfferHandsBackItsAnchorOnce() throws {
    let offer = ScrollReturnOffer()
    XCTAssertFalse(offer.isVisible)

    offer.present(returningTo: FeedViewportAnchor(postID: "p42", viewportY: -30, isAtTop: false), postOrdinal: 42)
    XCTAssertTrue(offer.isVisible)

    let anchor = try XCTUnwrap(offer.take())
    XCTAssertEqual(anchor.postID, "p42")
    XCTAssertEqual(anchor.viewportY, -30)
    XCTAssertFalse(offer.isVisible)
    XCTAssertNil(offer.take())
  }

  func testReturnOfferEndsWhenTheFeedChangesAboveItsPost() {
    let offer = ScrollReturnOffer()
    let anchor = FeedViewportAnchor(postID: "p30", viewportY: -8, isAtTop: false)

    offer.present(returningTo: anchor, postOrdinal: 30)
    offer.dismissIfFeedChanged(anchorPostOrdinal: 30)
    XCTAssertTrue(offer.isVisible, "posts added below the anchor must keep the offer")
    XCTAssertEqual(offer.anchor?.postID, "p30")

    offer.dismissIfFeedChanged(anchorPostOrdinal: 35)
    XCTAssertFalse(offer.isVisible, "posts added above the anchor, as a refresh does, must end the offer")
    XCTAssertNil(offer.take())

    offer.present(returningTo: anchor, postOrdinal: 30)
    offer.dismissIfFeedChanged(anchorPostOrdinal: 28)
    XCTAssertFalse(offer.isVisible, "posts removed above the anchor must end the offer")

    offer.present(returningTo: anchor, postOrdinal: 30)
    offer.dismissIfFeedChanged(anchorPostOrdinal: nil)
    XCTAssertFalse(offer.isVisible, "an anchor post that left the feed must end the offer")

    // A dismissed offer stays dismissed whatever the feed does next.
    offer.dismissIfFeedChanged(anchorPostOrdinal: 30)
    XCTAssertFalse(offer.isVisible)
  }

  func testReturnOfferFadesWithAPullAndEndsBeforeARefresh() {
    let offer = ScrollReturnOffer()
    let distance = ScrollReturnOffer.pullFadeDistance
    offer.present(returningTo: FeedViewportAnchor(postID: "p30", viewportY: 0, isAtTop: false), postOrdinal: 30)
    XCTAssertEqual(offer.pullFade, 0)

    // Scrolled content (negative overscroll) never fades the offer.
    offer.trackPull(overscroll: -200, isTouching: true)
    XCTAssertEqual(offer.pullFade, 0)

    offer.trackPull(overscroll: distance / 4, isTouching: true)
    XCTAssertEqual(offer.pullFade, 0.25, accuracy: 0.001)
    offer.trackPull(overscroll: distance / 2, isTouching: true)
    XCTAssertEqual(offer.pullFade, 0.5, accuracy: 0.001)
    // Easing the pull while still touching brings the offer back in proportion.
    offer.trackPull(overscroll: distance / 4, isTouching: true)
    XCTAssertEqual(offer.pullFade, 0.25, accuracy: 0.001)
    XCTAssertTrue(offer.isVisible)

    // Letting go: the spring back only ever restores the offer.
    offer.trackPull(overscroll: distance / 2, isTouching: false)
    XCTAssertEqual(offer.pullFade, 0.25, accuracy: 0.001)
    offer.trackPull(overscroll: 0, isTouching: false)
    XCTAssertEqual(offer.pullFade, 0)
    XCTAssertTrue(offer.isVisible)

    // A bounce from a fling past the top, with no finger down, never fades it.
    offer.trackPull(overscroll: distance * 3, isTouching: false)
    XCTAssertEqual(offer.pullFade, 0)
    XCTAssertTrue(offer.isVisible)

    // Pulling the full distance ends the offer before the refresh can start.
    offer.trackPull(overscroll: distance, isTouching: true)
    XCTAssertFalse(offer.isVisible)
    XCTAssertNil(offer.anchor)

    // A new offer starts fully opaque.
    offer.present(returningTo: FeedViewportAnchor(postID: "p31", viewportY: 0, isAtTop: false), postOrdinal: 31)
    XCTAssertEqual(offer.pullFade, 0)
    XCTAssertTrue(offer.isVisible)
    offer.dismiss()
  }

  func testReturnOfferDismissesAndExpiresWithResettableLifetime() async throws {
    let offer = ScrollReturnOffer()
    let first = FeedViewportAnchor(postID: "p10", viewportY: -12, isAtTop: false)
    let second = FeedViewportAnchor(postID: "p20", viewportY: -24, isAtTop: false)

    offer.present(returningTo: first, postOrdinal: 10, lifetime: .milliseconds(80))
    XCTAssertTrue(offer.isVisible)
    let firstPresentationID = offer.presentationID

    try await Task.sleep(for: .milliseconds(40))
    // Re-presenting replaces the anchor and resets the expiry timer.
    offer.present(returningTo: second, postOrdinal: 20, lifetime: .milliseconds(160))
    XCTAssertGreaterThan(offer.presentationID, firstPresentationID)
    try await Task.sleep(for: .milliseconds(60))
    XCTAssertTrue(offer.isVisible, "re-presenting must cancel the earlier expiry timer")
    XCTAssertEqual(offer.anchor?.postID, "p20")

    try await Task.sleep(for: .milliseconds(160))
    XCTAssertFalse(offer.isVisible, "offer must auto-dismiss once its lifetime elapses")
    XCTAssertNil(offer.anchor)
    XCTAssertNil(offer.take())

    offer.present(returningTo: first, postOrdinal: 10, lifetime: .seconds(10))
    XCTAssertTrue(offer.isVisible)
    offer.dismiss()
    XCTAssertFalse(offer.isVisible)
    XCTAssertNil(offer.anchor)
  }

  func testSwipePhysicsDismissesDownLeftRightAndRejectsUpwardOrSmallDrags() {
    // Tracking follows horizontal & downward 1:1 and rubber-bands upward drags.
    XCTAssertEqual(
      ScrollReturnSwipePhysics.trackedOffset(for: CGSize(width: -36, height: 24)),
      CGSize(width: -36, height: 24)
    )
    let upwardTracked = ScrollReturnSwipePhysics.trackedOffset(for: CGSize(width: 10, height: -50))
    XCTAssertEqual(upwardTracked.width, 10, accuracy: 0.01)
    XCTAssertEqual(upwardTracked.height, -10, accuracy: 0.01)

    // Dismiss progress clamps cleanly in 0...1 and ignores upward motion.
    XCTAssertEqual(ScrollReturnSwipePhysics.dismissProgress(for: .zero), 0, accuracy: 0.01)
    XCTAssertEqual(ScrollReturnSwipePhysics.dismissProgress(for: CGSize(width: 0, height: -40)), 0, accuracy: 0.01)
    XCTAssertEqual(ScrollReturnSwipePhysics.dismissProgress(for: CGSize(width: 0, height: 40)), 0.5, accuracy: 0.01)
    XCTAssertEqual(ScrollReturnSwipePhysics.dismissProgress(for: CGSize(width: -200, height: 0)), 1.0, accuracy: 0.01)

    // Easy dismissal across down, left, right, diagonal-down, and brisk short flicks.
    XCTAssertTrue(ScrollReturnSwipePhysics.shouldDismiss(translation: CGSize(width: 0, height: 30), velocity: .zero))
    XCTAssertTrue(ScrollReturnSwipePhysics.shouldDismiss(translation: CGSize(width: -44, height: 0), velocity: .zero))
    XCTAssertTrue(ScrollReturnSwipePhysics.shouldDismiss(translation: CGSize(width: 44, height: 0), velocity: .zero))
    XCTAssertTrue(ScrollReturnSwipePhysics.shouldDismiss(translation: CGSize(width: -30, height: 30), velocity: .zero))
    XCTAssertTrue(
      ScrollReturnSwipePhysics.shouldDismiss(
        translation: CGSize(width: 0, height: 12),
        velocity: CGSize(width: 0, height: 400)
      )
    )
    XCTAssertTrue(
      ScrollReturnSwipePhysics.shouldDismiss(
        translation: CGSize(width: -16, height: 0),
        velocity: CGSize(width: -500, height: 0)
      )
    )

    // Small wiggles and straight upward drags stay put and spring back.
    XCTAssertFalse(
      ScrollReturnSwipePhysics.shouldDismiss(
        translation: CGSize(width: 10, height: 8),
        velocity: CGSize(width: 40, height: 40)
      )
    )
    XCTAssertFalse(
      ScrollReturnSwipePhysics.shouldDismiss(
        translation: CGSize(width: 0, height: -70),
        velocity: CGSize(width: 0, height: -900)
      )
    )

    // Exit throw preserves swipe direction.
    let leftExit = ScrollReturnSwipePhysics.exitOffset(
      for: CGSize(width: -50, height: 8),
      velocity: CGSize(width: -400, height: 20)
    )
    XCTAssertLessThanOrEqual(leftExit.width, -170)

    let rightExit = ScrollReturnSwipePhysics.exitOffset(
      for: CGSize(width: 50, height: 4),
      velocity: CGSize(width: 450, height: 0)
    )
    XCTAssertGreaterThanOrEqual(rightExit.width, 170)

    let downExit = ScrollReturnSwipePhysics.exitOffset(
      for: CGSize(width: 6, height: 40),
      velocity: CGSize(width: 0, height: 380)
    )
    XCTAssertGreaterThanOrEqual(downExit.height, 120)
  }

  func testDriverRoundTripWithReturnAnchorRestoresDeepReadingPosition() async throws {
    let fixture = try Fixture()
    defer { fixture.window.isHidden = true }
    await fixture.apply(count: 300)
    fixture.jumpDeep(to: 200)
    fixture.collection.contentOffset.y += 45
    fixture.collection.layoutIfNeeded()

    let postIDAt: (IndexPath) -> String? = { "p\($0.item)" }
    let anchor = try XCTUnwrap(FeedViewportAnchor.capture(in: fixture.collection, postIDAt: postIDAt))
    XCTAssertEqual(anchor.postID, "p200")
    XCTAssertFalse(anchor.isAtTop)

    let driver = ScrollToTopDriver()
    fixture.onScrollingAnimationEnd = { driver.scrollingAnimationDidEnd() }
    driver.start(in: fixture.collection)
    try await waitUntilIdle(driver)

    XCTAssertEqual(fixture.distanceFromTop, 0, accuracy: 0.5)
    XCTAssertEqual(fixture.collection.indexPathsForVisibleItems.min(), IndexPath(item: 0, section: 0))

    anchor.restore(in: fixture.collection, indexPath: IndexPath(item: 200, section: 0))
    let restored = try XCTUnwrap(FeedViewportAnchor.capture(in: fixture.collection, postIDAt: postIDAt))
    XCTAssertEqual(restored.postID, "p200")
    XCTAssertEqual(restored.viewportY, anchor.viewportY, accuracy: 1.5)
  }

  func testDriverClampsOvershootWhenAnimatedPassLandsAboveTop() async throws {
    let fixture = try Fixture(topInset: 116)
    defer { fixture.window.isHidden = true }
    await fixture.apply(count: 60)
    fixture.collection.contentOffset.y = 300
    fixture.collection.layoutIfNeeded()

    let driver = ScrollToTopDriver()
    driver.start(in: fixture.collection)
    XCTAssertTrue(driver.isActive)

    // Simulate a large-title expansion overshooting contentOffset.y by 52pt above the top inset.
    fixture.collection.contentInset.top = 168
    fixture.collection.setContentOffset(CGPoint(x: 0, y: -220), animated: false)
    driver.scrollingAnimationDidEnd()

    XCTAssertFalse(driver.isActive)
    XCTAssertEqual(fixture.distanceFromTop, 0, accuracy: 0.5)
  }

  func testDriverDoesNotDisturbPullToRefreshOverscrollOnStart() async throws {
    let fixture = try Fixture(topInset: 168)
    defer { fixture.window.isHidden = true }
    await fixture.apply(count: 60)
    fixture.collection.setContentOffset(CGPoint(x: 0, y: -220), animated: false)
    fixture.collection.layoutIfNeeded()

    let driver = ScrollToTopDriver()
    driver.start(in: fixture.collection)

    XCTAssertFalse(driver.isActive)
    XCTAssertEqual(fixture.collection.contentOffset.y, -220, accuracy: 0.5)
  }

  private func waitUntilIdle(_ driver: ScrollToTopDriver, timeout: Duration = .seconds(6)) async throws {
    let deadline = ContinuousClock.now + timeout
    while driver.isActive {
      guard ContinuousClock.now < deadline else { return XCTFail("the driver never finished") }
      try await Task.sleep(for: .milliseconds(20))
    }
  }
}

@MainActor
@Suite("Feed scroll-to-top and return pill integration", .serialized)
struct FeedScrollReturnControllerTests {
  private struct NoAgePrompt: AgeRegulatoryChecking {
    func preflight() async -> PlatformAgeSignal { .none }
    func requestAgeBand(from viewController: UIViewController) async throws -> AgeBand? { nil }
  }

  private func makeAppState(_ name: String) async throws -> AppState {
    let client = await ATProtoClient(baseURL: try #require(URL(string: "https://\(name).invalid")))
    return AppState(userDID: "did:plc:\(name)", client: client, regulatoryChecker: NoAgePrompt())
  }

  private func makeTallPosts(count: Int, keyPrefix: String = "p") throws -> [CachedFeedViewPost] {
    let body = Array(repeating: "Scroll-to-top verification line for multi-line feed row sizing.", count: 4)
      .joined(separator: "\n")
    return try (0..<count).map { index in
      try FeedRowTestPosts.cachedPost(
        text: "Post \(keyPrefix)\(index)\n\(body)", postKey: "\(keyPrefix)\(index)")
    }
  }

  private func waitUntilNotScrolling(_ controller: FeedCollectionViewControllerIntegrated) async throws {
    let deadline = ContinuousClock.now + .seconds(6)
    while controller.isScrollingToTopForTesting {
      #expect(ContinuousClock.now < deadline, "scroll-to-top did not settle in time")
      if ContinuousClock.now >= deadline { break }
      try await Task.sleep(for: .milliseconds(20))
    }
  }

  @Test("Deep scroll-to-top offers return pill, preserves anchor on re-tap, and returns to reading post")
  func deepScrollOffersPreservesAndReturns() async throws {
    let appState = try await makeAppState("scrollreturnroundtrip")
    defer { appState.cleanup() }
    let posts = try makeTallPosts(count: 60)
    let host = try NativeFeedRowControllerHost(appState: appState, posts: posts)
    defer { host.tearDown() }

    await host.controller.performUpdate()
    _ = try await host.waitForPostCell(UICollectionViewCell.self)

    let collectionView = try #require(host.controller.collectionView)
    // Short scroll under minDistanceInViewports must NOT show the return pill.
    let shortDistance = collectionView.bounds.height * 0.5
    collectionView.setContentOffset(
      CGPoint(x: 0, y: shortDistance - collectionView.adjustedContentInset.top), animated: false)
    collectionView.layoutIfNeeded()
    host.controller.scrollToTopAnimatedForTesting()
    #expect(!host.controller.scrollReturnOfferForTesting.isVisible)
    try await waitUntilNotScrolling(host.controller)
    #expect(ScrollToTopDriver.distanceFromTop(in: collectionView) <= 1.0)

    // Jump deep into the feed (> 1.5 viewports), then simulate a status-bar tap followed by a
    // Home-tab re-tap while in flight: original anchor must survive and system flag must clear.
    collectionView.scrollToItem(at: IndexPath(item: 45, section: 0), at: .top, animated: false)
    collectionView.layoutIfNeeded()
    #expect(
      ScrollToTopDriver.distanceFromTop(in: collectionView)
        > collectionView.bounds.height * ScrollReturnOffer.minDistanceInViewports)

    _ = host.controller.scrollViewShouldScrollToTop(collectionView)
    let offered = try #require(host.controller.scrollReturnOfferForTesting.anchor)
    #expect(host.controller.scrollReturnOfferForTesting.isVisible)
    #expect(host.controller.isScrollingToTopForTesting)

    // Re-tapping via scrollToTopAnimated while system scroll is in flight keeps original anchor
    // and must not leak isSystemScrollToTopInFlight after the driver finishes.
    host.controller.scrollToTopAnimatedForTesting()
    #expect(host.controller.scrollReturnOfferForTesting.anchor?.postID == offered.postID)
    try await waitUntilNotScrolling(host.controller)
    #expect(!host.controller.isScrollingToTopForTesting)
    #expect(ScrollToTopDriver.distanceFromTop(in: collectionView) <= 1.0)
    #expect(host.controller.scrollReturnOfferForTesting.isVisible)

    // Tapping the return pill dismisses it and restores the offered reading post.
    host.controller.returnToOfferedReadingPositionForTesting()
    #expect(!host.controller.scrollReturnOfferForTesting.isVisible)
    let restoredVisibleIDs = collectionView.indexPathsForVisibleItems.compactMap { indexPath -> String? in
      guard indexPath.item < posts.count else { return nil }
      return posts[indexPath.item].id
    }
    #expect(restoredVisibleIDs.contains(offered.postID))
  }

  @Test("Scrolling away dismisses return pill and viewWillDisappear clears in-flight status-bar scroll")
  func scrollAwayDismissesAndDisappearCancelsInFlightScroll() async throws {
    let appState = try await makeAppState("scrollreturndismiss")
    defer { appState.cleanup() }
    let posts = try makeTallPosts(count: 60)
    let host = try NativeFeedRowControllerHost(appState: appState, posts: posts)
    defer { host.tearDown() }

    await host.controller.performUpdate()
    _ = try await host.waitForPostCell(UICollectionViewCell.self)

    let collectionView = try #require(host.controller.collectionView)
    collectionView.scrollToItem(at: IndexPath(item: 45, section: 0), at: .top, animated: false)
    collectionView.layoutIfNeeded()

    // Status-bar tap marks system scroll in flight; navigating away must cancel it cleanly.
    _ = host.controller.scrollViewShouldScrollToTop(collectionView)
    #expect(host.controller.isScrollingToTopForTesting)
    host.controller.beginAppearanceTransition(false, animated: false)
    host.controller.endAppearanceTransition()
    #expect(!host.controller.isScrollingToTopForTesting)

    // Scroll back to top cleanly, then scroll > 1 viewport down to auto-dismiss the offer.
    host.controller.scrollToTopAnimatedForTesting()
    try await waitUntilNotScrolling(host.controller)
    #expect(host.controller.scrollReturnOfferForTesting.isVisible)

    let awayY = collectionView.bounds.height * (ScrollReturnOffer.dismissDistanceInViewports + 0.5)
      - collectionView.adjustedContentInset.top
    collectionView.setContentOffset(CGPoint(x: 0, y: awayY), animated: false)
    collectionView.layoutIfNeeded()
    host.controller.scrollViewDidScroll(collectionView)
    #expect(!host.controller.scrollReturnOfferForTesting.isVisible)
  }

  @Test("Posts landing above the offered post end the return pill; posts below keep it")
  func feedChangesAboveTheAnchorDismissTheOffer() async throws {
    let appState = try await makeAppState("scrollreturnrefresh")
    defer { appState.cleanup() }
    let posts = try makeTallPosts(count: 60)
    let host = try NativeFeedRowControllerHost(appState: appState, posts: posts)
    defer { host.tearDown() }

    await host.controller.performUpdate()
    _ = try await host.waitForPostCell(UICollectionViewCell.self)

    let collectionView = try #require(host.controller.collectionView)
    collectionView.scrollToItem(at: IndexPath(item: 45, section: 0), at: .top, animated: false)
    collectionView.layoutIfNeeded()
    host.controller.scrollToTopAnimatedForTesting()
    try await waitUntilNotScrolling(host.controller)
    let offered = try #require(host.controller.scrollReturnOfferForTesting.anchor)
    #expect(host.controller.scrollReturnOfferForTesting.isVisible)

    // Older posts loaded below the reading post leave the way back where it was.
    let older = try makeTallPosts(count: 5, keyPrefix: "older")
    host.feedModel.posts = posts + older
    await host.controller.performUpdate()
    #expect(host.controller.scrollReturnOfferForTesting.isVisible)
    #expect(host.controller.scrollReturnOfferForTesting.anchor?.postID == offered.postID)

    // New posts above it, as a pull to refresh brings, end the offer.
    let newer = try makeTallPosts(count: 5, keyPrefix: "newer")
    host.feedModel.posts = newer + posts + older
    await host.controller.performUpdate()
    #expect(!host.controller.scrollReturnOfferForTesting.isVisible)
    #expect(host.controller.scrollReturnOfferForTesting.anchor == nil)
  }
}
#endif
