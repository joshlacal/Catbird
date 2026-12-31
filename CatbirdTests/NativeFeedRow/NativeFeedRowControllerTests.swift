#if os(iOS)
import Foundation
import Petrel
import SwiftUI
import Testing
import UIKit
@testable import Catbird

/// Native rows in the production feed controller react to trait and setting changes while on screen.
@MainActor
@Suite("Native feed rows in the feed controller", .serialized)
struct NativeFeedRowControllerTests {
  private struct NoAgePrompt: AgeRegulatoryChecking {
    func preflight() async -> PlatformAgeSignal { .none }
    func requestAgeBand(from viewController: UIViewController) async throws -> AgeBand? { nil }
  }

  private func makeAppState(_ name: String) async throws -> AppState {
    let client = await ATProtoClient(baseURL: try #require(URL(string: "https://\(name).invalid")))
    return AppState(userDID: "did:plc:\(name)", client: client, regulatoryChecker: NoAgePrompt())
  }

  @Test("An embedded feed connects navigation scrolling and preserves a replacement scroll view")
  func navigationScrollingFollowsVisibleFeed() async throws {
    let appState = try await makeAppState("nativerownavigation")
    defer { appState.cleanup() }
    let post = try FeedRowTestPosts.cachedPost(postKey: "navigation")
    let host = try NativeFeedRowControllerHost(appState: appState, posts: [post])
    defer { host.tearDown() }

    host.window.isHidden = true
    host.window.rootViewController = nil
    let owner = UIViewController()
    // Another scroll view makes automatic hierarchy discovery ambiguous.
    owner.view.addSubview(UIScrollView(frame: owner.view.bounds))
    let container = UIViewController()
    owner.addChild(container)
    owner.view.addSubview(container.view)
    container.didMove(toParent: owner)
    container.addChild(host.controller)
    container.view.addSubview(host.controller.view)
    host.controller.didMove(toParent: container)
    let navigation = UINavigationController(rootViewController: owner)
    host.window.rootViewController = navigation
    host.window.isHidden = false
    host.window.layoutIfNeeded()
    // Drive lifecycle hooks explicitly; window appearance delivery is asynchronous.
    host.controller.viewWillAppear(false)
    host.controller.viewDidAppear(false)

    #expect(owner.contentScrollView(for: .top) === host.controller.collectionView)
    #expect(owner.contentScrollView(for: .bottom) === host.controller.collectionView)

    host.controller.viewWillDisappear(false)
    host.controller.viewDidDisappear(false)
    // Clearing the explicit registration restores UIKit's automatic discovery.
    // Remove the outgoing child before checking that it is no longer observed.
    host.controller.willMove(toParent: nil)
    host.controller.view.removeFromSuperview()
    host.controller.removeFromParent()
    #expect(owner.contentScrollView(for: .top) !== host.controller.collectionView)
    #expect(owner.contentScrollView(for: .bottom) !== host.controller.collectionView)

    container.addChild(host.controller)
    container.view.addSubview(host.controller.view)
    host.controller.didMove(toParent: container)
    host.controller.viewWillAppear(false)
    host.controller.viewDidAppear(false)
    #expect(owner.contentScrollView(for: .top) === host.controller.collectionView)

    let replacement = UIScrollView()
    owner.view.addSubview(replacement)
    owner.setContentScrollView(replacement, for: .all)
    host.controller.viewWillDisappear(false)
    host.controller.viewDidDisappear(false)
    #expect(owner.contentScrollView(for: .top) === replacement)
    #expect(owner.contentScrollView(for: .bottom) === replacement)
  }

    @Test("A horizontal size class change moves visible native rows into the regular-width lane at once")
  func sizeClassChangeRelaysOutVisibleRows() async throws {
    let appState = try await makeAppState("nativerowsizeclass")
    defer { appState.cleanup() }
    let post = try FeedRowTestPosts.cachedPost(postKey: "sizeclass")
    let host = try NativeFeedRowControllerHost(appState: appState, posts: [post], width: 1000)
    defer { host.tearDown() }
    host.controller.traitOverrides.horizontalSizeClass = .compact
    await host.controller.performUpdate()
    let compact = try #require(try await host.waitForPostCell(NativeFeedPostCell.self))
    let m = FeedRowMetrics.self
    let fullLaneAvatarX = m.rowHorizontal + m.avatarColumnInset + (m.avatarColumnWidth - m.avatarSize) / 2
    #expect(compact.avatarViewForTesting.frame.minX == fullLaneAvatarX)

    // No snapshot is applied in between: the trait change itself must relay out the visible row.
    host.controller.traitOverrides.horizontalSizeClass = .regular
    host.window.layoutIfNeeded()
    let cell = try #require(host.controller.collectionView.cellForItem(at: IndexPath(item: 0, section: 0)) as? NativeFeedPostCell)
    cell.layoutIfNeeded()
    let typography = try #require(host.controller.nativeRowsForTesting.typography)
    let expectedLaneWidth = FeedRowMetrics.regularWidthContent(
      for: typography.body.pointSize,
      lineSpacingMultiplier: appState.fontManager.lineSpacingMultiplier)
    let laneX = (1000 - expectedLaneWidth) / 2
    #expect(cell.avatarViewForTesting.frame.minX == laneX + fullLaneAvatarX)
    #expect(cell.dividerForTesting.frame.width == 1000)
  }

  /// The cell provider only dequeues a native cell once a snapshot resolved the row settings; a
  /// row configured without them takes the bail-out path, which must not leave the reused cell
  /// showing its previous post.
  @Test("A native row configured without row settings shows none of the reused cell's text")
  func bailOutClearsReusedText() async throws {
    let appState = try await makeAppState("nativerowbailout")
    defer { appState.cleanup() }
    let sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
    defer { sceneContext.invalidate() }
    // A row decided by a coordinator whose settings are resolved.
    let deciding = NativeFeedRowCoordinator(
        navigationPath: .constant(CatbirdNavigationPath()), appState: appState, sceneContext: sceneContext)
    let post = try FeedRowTestPosts.cachedPost(postKey: "bailout")
    let byID = [post.id: post]
    deciding.beginSnapshot(
      posts: byID, signatures: byID.mapValues(FeedPostContentSignature.init),
      traits: UITraitCollection { traits in traits.displayScale = 3 })
    let row = try #require(deciding.nativeRow(forPostID: post.id))

    // A controller that has applied no snapshot has no row settings.
    let viewport = sceneContext.feedViewportStore.state(
      accountDID: appState.userDID, feedIdentifier: FetchType.timeline.identifier)
    let model = FeedModel(feedManager: FeedManager(client: nil, fetchType: .timeline), appState: appState)
    let state = FeedStateManager(appState: appState, feedModel: model, feedType: .timeline, initialScenePhase: .background)
    defer { state.cleanup() }
    let controller = FeedCollectionViewControllerIntegrated(
      stateManager: state, viewportState: viewport, sceneContext: sceneContext,
        navigationPath: .constant(CatbirdNavigationPath()))
    controller.loadViewIfNeeded()
    try #require(controller.nativeRowsForTesting.typography == nil)

    let (cell, previous) = try NativeFeedRowTestFactory.configuredCell(text: "the previous post")
    cell.prepareForReuse()
    try #require(cell.textViewForTesting.attributedText === previous.text)
    controller.configureNativeCellForTesting(cell, row: row)
    #expect(cell.textViewForTesting.attributedText == nil)
    #expect(cell.postURI == nil)
    }

    @Test("A post keeps its cell and its height when its Smart Filter answer arrives")
    func smartFilterAnswerKeepsTheRow() async throws {
      let appState = try await makeAppState("nativerowpending")
      defer { appState.cleanup() }
      let post = try FeedRowTestPosts.cachedPost(postKey: "pending")
      post.isSmartFilterPending = true
      let host = try NativeFeedRowControllerHost(appState: appState, posts: [post])
      defer { host.tearDown() }
      await host.controller.performUpdate()
      let pending = try #require(try await host.waitForPostCell(NativeFeedPostCell.self))
      let mark = try #require(pending.smartFilterMarkForTesting)
      #expect(!mark.isHidden)
      let frame = pending.frame

      post.isSmartFilterPending = false
      await host.controller.performUpdate()
      let settled = try #require(
        try await host.waitForPostCell(NativeFeedPostCell.self) { $0.smartFilterMarkForTesting?.isHidden != false })
      #expect(settled === pending)
      #expect(settled.frame == frame)
    }

    @Test("A native post that changes shape is redrawn in the cell already on screen")
    func shapeChangeKeepsTheCell() async throws {
      let appState = try await makeAppState("nativerowshape")
      defer { appState.cleanup() }
      let plain = try FeedRowTestPosts.cachedPost(postKey: "shape")
      let host = try NativeFeedRowControllerHost(appState: appState, posts: [plain])
      defer { host.tearDown() }
      await host.controller.performUpdate()
      let before = try #require(try await host.waitForPostCell(NativeFeedPostCell.self))
      let plainHeight = before.frame.height

      let withImage = try FeedRowTestPosts.cachedPost(embed: FeedRowTestPosts.imagesEmbed(count: 1), postKey: "shape")
      try #require(withImage.id == plain.id)
      host.feedModel.posts = [withImage]
      await host.controller.performUpdate()
      let after = try #require(
        try await host.waitForPostCell(NativeFeedPostCell.self) { $0.imageGridViewForTesting?.isHidden == false })
      #expect(after === before)
      #expect(after.frame.height > plainHeight)
  }

  @Test("Hiding verification badges while rows are on screen removes the badge from them")
  func hidingBadgesReconfiguresVisibleRows() async throws {
    let appState = try await makeAppState("nativerowbadges")
    defer { appState.cleanup() }
    let post = try FeedRowTestPosts.cachedPost(
      displayName: "Alice Rivera", postKey: "badges", authorDID: VerificationBadge.selfVerifiedDID)
    let host = try NativeFeedRowControllerHost(appState: appState, posts: [post])
    defer { host.tearDown() }
    await host.controller.performUpdate()
    let shown = try #require(try await host.waitForPostCell(NativeFeedPostCell.self))
    #expect(!shown.headerViewForTesting.badgeViewForTesting.isHidden)

    appState.preferencesManager.hideVerificationBadges = true
    let hidden = try await host.waitForPostCell(NativeFeedPostCell.self) {
      $0.headerViewForTesting.badgeViewForTesting.isHidden
    }
    #expect(hidden != nil)
  }
  }

  // MARK: - Safe areas

  extension NativeFeedRowControllerTests {
    @Test("Landscape horizontal safe-area insets settle without a reconfigure loop and align every row")
  func landscapeSafeAreaInsetsSettleWithoutHorizontalLoop() async throws {
    let appState = try await makeAppState("nativerowlandscape")
    defer { appState.cleanup() }
    let first = try FeedRowTestPosts.cachedPost(text: "First landscape post", withImageEmbed: true, postKey: "land-1")
    let second = try FeedRowTestPosts.cachedPost(text: "Second landscape post", withImageEmbed: true, postKey: "land-2")
      let third = try FeedRowTestPosts.cachedPost(
        text: "Third landscape post", authorBlockedViewer: true, postKey: "land-3")
      let host = try NativeFeedRowControllerHost(appState: appState, posts: [first, second, third], width: 932)
    defer { host.tearDown() }
    host.controller.traitOverrides.horizontalSizeClass = .regular
    host.controller.additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: 59, bottom: 0, right: 59)
    host.window.layoutIfNeeded()
    host.controller.enableUpdateDiagnostics()
    await host.controller.performUpdate()
    _ = try #require(try await host.waitForPostCell(NativeFeedPostCell.self))

    // Pump layout and any pending reconfigures to verify zero ping-pong loop.
    var observedAvatarScreenXs: [CGFloat] = []
    for _ in 0..<8 {
      host.window.layoutIfNeeded()
      host.controller.collectionView.layoutIfNeeded()
      if host.controller.nativeRowsForTesting.hasPendingReconfigure {
        await host.controller.performUpdate()
        host.window.layoutIfNeeded()
        host.controller.collectionView.layoutIfNeeded()
      }
      if let live0 = host.controller.collectionView.cellForItem(at: IndexPath(item: 0, section: 0)) as? NativeFeedPostCell {
        let avatarInWindow = live0.avatarViewForTesting.convert(live0.avatarViewForTesting.bounds, to: host.window)
        observedAvatarScreenXs.append(avatarInWindow.minX)
      }
      try await Task.sleep(for: .milliseconds(20))
    }

    let finalCell0 = try #require(
      host.controller.collectionView.cellForItem(at: IndexPath(item: 0, section: 0)) as? NativeFeedPostCell
    )
    let finalCell1 = host.controller.collectionView.cellForItem(at: IndexPath(item: 1, section: 0)) as? NativeFeedPostCell
    let m = FeedRowMetrics.self
    let fullLaneAvatarX = m.rowHorizontal + m.avatarColumnInset + (m.avatarColumnWidth - m.avatarSize) / 2
    let expectedAvatarScreenX = (932 - m.maxRegularWidthContent) / 2 + fullLaneAvatarX
    let finalAvatar0ScreenX = finalCell0.avatarViewForTesting.convert(finalCell0.avatarViewForTesting.bounds, to: host.window).minX
    let finalAvatar1ScreenX = finalCell1?.avatarViewForTesting.convert(finalCell1!.avatarViewForTesting.bounds, to: host.window).minX

      // Scroll to a row with a SwiftUI view and verify its contentView frame matches the others'.
    host.controller.collectionView.scrollToItem(at: IndexPath(item: 2, section: 0), at: .top, animated: false)
    host.window.layoutIfNeeded()
    host.controller.collectionView.layoutIfNeeded()
      let lastCell = try #require(
        host.controller.collectionView.cellForItem(at: IndexPath(item: 2, section: 0)) as? NativeFeedPostCell
    )
      #expect(abs(lastCell.contentView.frame.minX - finalCell0.contentView.frame.minX) < 1.0)
      #expect(abs(lastCell.contentView.frame.width - finalCell0.contentView.frame.width) < 1.0)

    let diag = try #require(host.controller.updateDiagnostics)
    #expect(!host.controller.nativeRowsForTesting.hasPendingReconfigure)
    #expect(host.controller.nativeRowsForTesting.layoutWidth(forBoundsWidth: 932) == 814)
    #expect(diag.postConfigurations <= 6, "Expected bounded postConfigurations, got \(diag.postConfigurations)")
    #expect(Set(observedAvatarScreenXs).count == 1, "Expected stable avatar X, observed \(observedAvatarScreenXs)")
    #expect(abs(finalAvatar0ScreenX - expectedAvatarScreenX) < 1.0,
      "Expected cell0 avatar at \(expectedAvatarScreenX), got \(finalAvatar0ScreenX)")
    if let finalAvatar1ScreenX {
      #expect(abs(finalAvatar1ScreenX - expectedAvatarScreenX) < 1.0,
        "Expected cell1 avatar at \(expectedAvatarScreenX), got \(finalAvatar1ScreenX)")
    }
  }

  @Test("Compact landscape horizontal safe-area insets keep native rows inside the safe area")
  func compactLandscapeSafeAreaInsetsKeepRowsInsideSafeArea() async throws {
    let appState = try await makeAppState("nativerowcompactlandscape")
    defer { appState.cleanup() }
    let post = try FeedRowTestPosts.cachedPost(text: "Compact landscape post", withImageEmbed: true, postKey: "compact-land")
    let host = try NativeFeedRowControllerHost(appState: appState, posts: [post], width: 874)
    defer { host.tearDown() }
    host.controller.traitOverrides.horizontalSizeClass = .compact
    host.controller.additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: 62, bottom: 0, right: 62)
    host.window.layoutIfNeeded()
    await host.controller.performUpdate()

    let cell = try #require(try await host.waitForPostCell(NativeFeedPostCell.self))
    host.window.layoutIfNeeded()
    host.controller.collectionView.layoutIfNeeded()

    let m = FeedRowMetrics.self
    let fullLaneAvatarX = m.rowHorizontal + m.avatarColumnInset + (m.avatarColumnWidth - m.avatarSize) / 2
    let avatarInWindow = cell.avatarViewForTesting.convert(cell.avatarViewForTesting.bounds, to: host.window)
    #expect(abs(cell.contentView.frame.width - 750) < 1.0)
    #expect(abs(avatarInWindow.minX - (62 + fullLaneAvatarX)) < 1.0)
    #expect(!host.controller.nativeRowsForTesting.hasPendingReconfigure)
    #expect(host.controller.nativeRowsForTesting.layoutWidth(forBoundsWidth: 874) == 750)
  }

  @Test("Changing horizontal safe-area insets relays out visible native rows cleanly in both directions")
  func horizontalSafeAreaTransitionRelaysOutVisibleRows() async throws {
    let appState = try await makeAppState("nativerowsafeareatransition")
    defer { appState.cleanup() }
    let post = try FeedRowTestPosts.cachedPost(text: "Safe area transition post", postKey: "sa-transition")
    let host = try NativeFeedRowControllerHost(appState: appState, posts: [post], width: 932)
    defer { host.tearDown() }
    host.controller.traitOverrides.horizontalSizeClass = .regular
    host.window.layoutIfNeeded()
    await host.controller.performUpdate()

    let m = FeedRowMetrics.self
    let fullLaneAvatarX = m.rowHorizontal + m.avatarColumnInset + (m.avatarColumnWidth - m.avatarSize) / 2
    let expectedAvatarScreenX = (932 - m.maxRegularWidthContent) / 2 + fullLaneAvatarX

    let initial = try #require(try await host.waitForPostCell(NativeFeedPostCell.self))
    #expect(abs(initial.avatarViewForTesting.convert(initial.avatarViewForTesting.bounds, to: host.window).minX - expectedAvatarScreenX) < 1.0)

    // Apply landscape safe-area insets without resizing the window.
    host.controller.additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: 59, bottom: 0, right: 59)
    host.window.layoutIfNeeded()
    host.controller.collectionView.layoutIfNeeded()
    try await Task.sleep(for: .milliseconds(50))
    host.window.layoutIfNeeded()
    host.controller.collectionView.layoutIfNeeded()

    let insetCell = try #require(
      host.controller.collectionView.cellForItem(at: IndexPath(item: 0, section: 0)) as? NativeFeedPostCell
    )
    let insetAvatarX = insetCell.avatarViewForTesting.convert(insetCell.avatarViewForTesting.bounds, to: host.window).minX
    #expect(abs(insetAvatarX - expectedAvatarScreenX) < 1.0)
    #expect(!host.controller.nativeRowsForTesting.hasPendingReconfigure)

    // Remove landscape safe-area insets.
    host.controller.additionalSafeAreaInsets = .zero
    host.window.layoutIfNeeded()
    host.controller.collectionView.layoutIfNeeded()
    try await Task.sleep(for: .milliseconds(50))
    host.window.layoutIfNeeded()
    host.controller.collectionView.layoutIfNeeded()

    let restoredCell = try #require(
      host.controller.collectionView.cellForItem(at: IndexPath(item: 0, section: 0)) as? NativeFeedPostCell
    )
    let restoredAvatarX = restoredCell.avatarViewForTesting.convert(restoredCell.avatarViewForTesting.bounds, to: host.window).minX
    #expect(abs(restoredAvatarX - expectedAvatarScreenX) < 1.0)
    #expect(!host.controller.nativeRowsForTesting.hasPendingReconfigure)
  }
}
#endif
