#if os(iOS)
import Foundation
import Petrel
import SwiftUI
import Testing
import UIKit
@testable import Catbird

@MainActor
@Suite("Native feed row coordinator", .serialized)
struct NativeFeedRowCoordinatorTests {
  private struct NoAgePrompt: AgeRegulatoryChecking {
    func preflight() async -> PlatformAgeSignal { .none }
    func requestAgeBand(from viewController: UIViewController) async throws -> AgeBand? { nil }
  }

  /// A coordinator for a signed-in account that is not connected to any server.
  @MainActor
  private final class Fixture {
    let appState: AppState
    let sceneContext: SceneNavigationContext
    let coordinator: NativeFeedRowCoordinator
    let traits = UITraitCollection { traits in
      traits.horizontalSizeClass = .compact
      traits.displayScale = 3
    }

      init(translate: FeedPostTranslator.Translate? = nil) async throws {
      let client = await ATProtoClient(baseURL: try #require(URL(string: "https://native-row-coordinator.invalid")))
      appState = AppState(userDID: "did:plc:nativerowcoordinator", client: client, regulatoryChecker: NoAgePrompt())
      sceneContext = SceneNavigationContext(appState: appState, sceneID: UUID())
      coordinator = NativeFeedRowCoordinator(
          navigationPath: .constant(CatbirdNavigationPath()), appState: appState, sceneContext: sceneContext,
          translator: FeedPostTranslator(translateOverride: translate))
    }

    /// Begins and applies a snapshot of `posts`, as the controller does for an update it applies.
    func show(_ posts: [CachedFeedViewPost]) {
      let byID = Dictionary(uniqueKeysWithValues: posts.map { ($0.id, $0) })
      coordinator.beginSnapshot(posts: byID, signatures: byID.mapValues(FeedPostContentSignature.init), traits: traits)
      coordinator.didApplySnapshot()
    }

    func tearDown() {
      sceneContext.invalidate()
      appState.cleanup()
    }
  }

  @Test("A blank display name shows the handle alone and no badge, as the hosted header does")
  func blankDisplayNameHidesBadge() async throws {
    let fixture = try await Fixture()
    defer { fixture.tearDown() }
    let named = try FeedRowTestPosts.cachedPost(
      displayName: "Alice Rivera", postKey: "named", authorDID: VerificationBadge.selfVerifiedDID)
    let blank = try FeedRowTestPosts.cachedPost(
      displayName: "   ", postKey: "blank", authorDID: VerificationBadge.selfVerifiedDID)
    fixture.show([named, blank])

    let namedRow = try #require(fixture.coordinator.nativeRow(forPostID: named.id))
    #expect(namedRow.displayName == "Alice Rivera")
    #expect(namedRow.verification == .regular)
    #expect(namedRow.handle == "@author.test")

    let blankRow = try #require(fixture.coordinator.nativeRow(forPostID: blank.id))
    #expect(blankRow.displayName.isEmpty)
    #expect(blankRow.verification == nil)
    let content = try #require(fixture.coordinator.content(for: blankRow, width: 402))
    #expect(content.layout.badgeFrame == nil)
    #expect(content.layout.handleFrame?.minX == content.layout.nameFrame.minX)
  }

  @Test("Hiding verification badges removes the badge and the space reserved for it")
  func hiddenBadges() async throws {
    let fixture = try await Fixture()
    defer { fixture.tearDown() }
    let post = try FeedRowTestPosts.cachedPost(displayName: "Alice Rivera", authorDID: VerificationBadge.selfVerifiedDID)
    fixture.show([post])
    let shown = try #require(fixture.coordinator.nativeRow(forPostID: post.id))
    #expect(try #require(fixture.coordinator.content(for: shown, width: 402)).layout.badgeFrame != nil)

    fixture.appState.preferencesManager.hideVerificationBadges = true
    fixture.show([post])
    let hidden = try #require(fixture.coordinator.nativeRow(forPostID: post.id))
    #expect(hidden.verification == nil)
    let content = try #require(fixture.coordinator.content(for: hidden, width: 402))
    #expect(content.verification == nil)
    #expect(content.layout.badgeFrame == nil)
  }

    @Test("A row keeps the cell pool it was first dequeued from when its content takes another shape")
    func shapeChangeKeepsThePool() async throws {
    let fixture = try await Fixture()
      defer { fixture.tearDown() }
      fixture.show([try FeedRowTestPosts.cachedPost()])
      let id = try FeedRowTestPosts.cachedPost().id
      #expect(fixture.coordinator.dequeueArchetype(forPostID: id) == .plain)

      let withImage = try FeedRowTestPosts.cachedPost(withImageEmbed: true)
      #expect(withImage.id == id)
      fixture.show([withImage])
      #expect(fixture.coordinator.nativeRow(forPostID: id)?.cellArchetype == .images)
      #expect(fixture.coordinator.dequeueArchetype(forPostID: id) == .plain)

      fixture.show([])
      fixture.show([withImage])
      #expect(fixture.coordinator.dequeueArchetype(forPostID: id) == .images, "a row that left starts over")
  }

  @Test("Links are drawn as the hosted row's Text draws them for each link style", arguments: [
    (PostLinkPresentationStyle.color, PostLinkPresentationStyle.color, true),
    (.both, .both, true),
    (.disabled, .color, false),
    (.underline, .both, false),
  ])
  func linkPresentationMatchesHostedText(
    style: PostLinkPresentationStyle, drawnStyle: PostLinkPresentationStyle, usesAccent: Bool
  ) {
    let accent = UIColor.systemBlue
    let tint = UIColor.systemOrange
    let presentation = NativeFeedRowCoordinator.linkPresentation(for: style, accent: accent, tint: tint)
    #expect(presentation.style == drawnStyle)
    #expect(presentation.color == (usesAccent ? accent : tint))
  }

  @Test("Rows are laid out for the regular size class's centered content width")
  func regularWidthCentersContent() async throws {
    let fixture = try await Fixture()
    defer { fixture.tearDown() }
    let post = try FeedRowTestPosts.cachedPost()
    let regular = UITraitCollection { traits in
      traits.horizontalSizeClass = .regular
      traits.displayScale = 2
    }
    let byID = [post.id: post]
    fixture.coordinator.beginSnapshot(posts: byID, signatures: byID.mapValues(FeedPostContentSignature.init), traits: regular)
    let row = try #require(fixture.coordinator.nativeRow(forPostID: post.id))
    let layout = try #require(fixture.coordinator.content(for: row, width: 1000)).layout
    let typography = try #require(fixture.coordinator.typography)
    let expectedLaneWidth = FeedRowMetrics.regularWidthContent(
      for: typography.body.pointSize,
      lineSpacingMultiplier: fixture.appState.fontManager.lineSpacingMultiplier)
    let expectedLaneX = (1000 - expectedLaneWidth) / 2
    #expect(layout.width == 1000)
    #expect(layout.avatarFrame.minX == expectedLaneX + FeedRowMetrics.rowHorizontal + FeedRowMetrics.avatarColumnInset + 3)
    #expect(layout.dividerFrame.width == 1000)
  }

  #if DEBUG
  @Test("Regular-width native rows update their Measure lane when font size or line spacing changes")
  func regularWidthFollowsFontSizeAndLineSpacing() async throws {
    let previousOverride = FontManager.overrideContentSizeCategory
    FontManager.overrideContentSizeCategory = .large
    AppUIFont.clearCache()
    defer {
      FontManager.overrideContentSizeCategory = previousOverride
      AppUIFont.clearCache()
    }

    let fixture = try await Fixture()
    defer { fixture.tearDown() }
    let post = try FeedRowTestPosts.cachedPost(postKey: "measure-dynamic")
    let regular = UITraitCollection { traits in
      traits.horizontalSizeClass = .regular
      traits.preferredContentSizeCategory = .large
      traits.displayScale = 2
    }
    let byID = [post.id: post]
    let baseInset = FeedRowMetrics.rowHorizontal + FeedRowMetrics.avatarColumnInset + 3

    let scenarios: [(key: String, fontSize: String, lineSpacing: String)] = [
      ("small", "small", "normal"),
      ("default", "default", "normal"),
      ("large", "large", "normal"),
      ("tight", "default", "tight"),
      ("relaxed", "default", "relaxed"),
    ]

    var resolvedWidths: [String: CGFloat] = [:]
    for scenario in scenarios {
      fixture.appState.fontManager.fontSize = scenario.fontSize
      fixture.appState.fontManager.lineSpacing = scenario.lineSpacing
      AppUIFont.clearCache()
      fixture.coordinator.beginSnapshot(posts: byID, signatures: byID.mapValues(FeedPostContentSignature.init), traits: regular)
      let row = try #require(fixture.coordinator.nativeRow(forPostID: post.id))
      let layout = try #require(fixture.coordinator.content(for: row, width: 1000)).layout
      let expectedLaneWidth = Measure.width(
        for: .feed,
        fontManager: fixture.appState.fontManager,
        contentSize: .large)
      resolvedWidths[scenario.key] = expectedLaneWidth
      let expectedX = (1000 - expectedLaneWidth) / 2 + baseInset
      #expect(layout.avatarFrame.minX == expectedX, "fontSize=\(scenario.fontSize) lineSpacing=\(scenario.lineSpacing)")
    }

    let smallWidth = try #require(resolvedWidths["small"])
    let defaultWidth = try #require(resolvedWidths["default"])
    let largeWidth = try #require(resolvedWidths["large"])
    let tightWidth = try #require(resolvedWidths["tight"])
    let relaxedWidth = try #require(resolvedWidths["relaxed"])
    #expect(smallWidth == 520)
    #expect(defaultWidth == 596)
    #expect(tightWidth == 572)
    #expect(relaxedWidth == 624)
    #expect(smallWidth < defaultWidth && defaultWidth < largeWidth)
    #expect(tightWidth < defaultWidth && defaultWidth < relaxedWidth)
  }
  #endif

  /// The hosted row's environment font follows the trait collection, which `FontManager` caps at
  /// the app's Dynamic Type limit; the system's own setting can be larger.
  @Test("Row typography follows the collection view's content size, not the system's")
  func typographyFollowsTraitContentSize() async throws {
    let fixture = try await Fixture()
    defer { fixture.tearDown() }
    let post = try FeedRowTestPosts.cachedPost()
    let capped = fixture.traits.modifyingTraits { $0.preferredContentSizeCategory = .accessibilityMedium }
    let byID = [post.id: post]
    fixture.coordinator.beginSnapshot(posts: byID, signatures: byID.mapValues(FeedPostContentSignature.init), traits: capped)
    let typography = try #require(fixture.coordinator.typography)
    #expect(typography.separatorLineHeight == FeedRowTypography.separatorLineHeight(contentSize: .accessibilityMedium))
    #expect(typography.optionsGlyphSize == FeedRowTypography.optionsGlyphSize(contentSize: .accessibilityMedium))

    let larger = capped.modifyingTraits { $0.preferredContentSizeCategory = .accessibilityExtraLarge }
    #expect(fixture.coordinator.updateTraits(larger))
    let updated = try #require(fixture.coordinator.typography)
    #expect(updated.separatorLineHeight == FeedRowTypography.separatorLineHeight(contentSize: .accessibilityExtraLarge))
    #expect(updated.optionsGlyphSize == FeedRowTypography.optionsGlyphSize(contentSize: .accessibilityExtraLarge))
  }

  // MARK: - Post Models

    @Test("Only the current main item asks the live row for preference actions")
    func preferenceBelongsToCurrentItem() async throws {
      let fixture = try await Fixture()
      defer { fixture.tearDown() }
      let coordinator = fixture.coordinator
      let post = try FeedRowTestPosts.cachedPost()
      let different = try FeedRowTestPosts.cachedPost(postKey: "different").feedViewPost.post
      let target = FeedInteractionTarget(
        feedURI: "at://did:plc:generator/app.bsky.feed.generator/fixture", generatorDID: "did:plc:generator")
      coordinator.update(appState: fixture.appState, sceneContext: fixture.sceneContext, feedInteractionTarget: target)
      fixture.show([post])
      let row = try #require(coordinator.nativeRow(forPostID: post.id))
      var requested: [String] = []
      coordinator.preferenceForRow = { id in
        requested.append(id)
        return nil
      }
      let actions = coordinator.actions(for: row)
      _ = actions.optionsMenu(row.post)
      #expect(requested == [post.id])
      _ = actions.optionsMenu(different)
      fixture.show([])
      _ = actions.optionsMenu(row.post)
      #expect(requested == [post.id])
    }

  /// The options menu creates the models through its real call site.
  @Test("Menu models reconcile against the feed payload, so a decision made elsewhere stays", arguments: [true, false])
  func modelsKeepDecisionsMadeElsewhere(like: Bool) async throws {
    let fixture = try await Fixture()
    defer { fixture.tearDown() }
    let post = try FeedRowTestPosts.cachedPost(
      postKey: like ? "decidedunlike" : "decidedunrepost", liked: like, reposted: !like)
    fixture.show([post])
    let row = try #require(fixture.coordinator.nativeRow(forPostID: post.id))
    let uri = row.post.uri.uriString()
    let manager = fixture.appState.postShadowManager
    // Unliked (or un-reposted) elsewhere; the feed still holds the old payload.
    if like {
      await manager.setLiked(postUri: uri, isLiked: false)
    } else {
      await manager.setReposted(postUri: uri, isReposted: false)
    }
    // The row's live stream delivers the shadow-merged post, as it does for a row on screen.
    for await merged in await fixture.coordinator.shadowUpdates(for: row)(uri) {
      #expect(like ? merged.viewer?.like == nil : merged.viewer?.repost == nil)
      break
    }

    _ = fixture.coordinator.actions(for: row).optionsMenu(row.post)
    let models = try #require(fixture.coordinator.activeMenuModels)
    await models.reconciled()
    let merged = await manager.mergeShadow(post: row.post)
    if like {
      #expect(merged.viewer?.like == nil)
      #expect(!models.postViewModel.isLiked)
    } else {
      #expect(merged.viewer?.repost == nil)
      #expect(!models.postViewModel.isReposted)
    }
  }

  @Test("Action models follow refreshed viewer state when the post record is unchanged",
        arguments: [true, false], [true, false])
  func refreshedViewerStateUpdatesExistingActionModels(liked: Bool, capturedOldRow: Bool) async throws {
    let fixture = try await Fixture()
    defer { fixture.tearDown() }
    let original = try FeedRowTestPosts.cachedPost(
      likeCount: liked ? 2 : 3, postKey: "viewerrefresh", liked: !liked, reposted: liked,
      repostCount: liked ? 1 : 2, bookmarked: !liked)
    fixture.show([original])
    let originalRow = try #require(fixture.coordinator.nativeRow(forPostID: original.id))
    // Opening the menu creates action models before a later server refresh updates this row.
    _ = fixture.coordinator.actions(for: originalRow).optionsMenu(originalRow.post)
    let initialModels = try #require(fixture.coordinator.activeMenuModels)
    await initialModels.reconciled()
    #expect(initialModels.postViewModel.isLiked == !liked)
    #expect(initialModels.postViewModel.isReposted == liked)

    let refreshed = try FeedRowTestPosts.cachedPost(
      likeCount: liked ? 3 : 2, postKey: "viewerrefresh", liked: liked, reposted: !liked,
      repostCount: liked ? 2 : 1, bookmarked: liked)
    initialModels.postState.showingReportView = true
    fixture.show([refreshed])
    // A snapshot refresh also reaches models an already-running action is waiting on;
    // another menu/action access is not required to enqueue the newest reconciliation.
    await initialModels.reconciled()
    #expect(initialModels.postViewModel.isLiked == liked)
    #expect(initialModels.postViewModel.isBookmarked == liked)
    let refreshedRow = try #require(fixture.coordinator.nativeRow(forPostID: refreshed.id))
    #expect(refreshedRow.post.cid == originalRow.post.cid)
    let content = try #require(fixture.coordinator.content(for: refreshedRow, width: 402))
    #expect(content.actionBarState.isLiked == liked)
    #expect(content.actionBarState.isReposted == !liked)

    if capturedOldRow {
      // The old cell's asynchronously delivered stream must not make the current menu stale.
      for await _ in await fixture.coordinator.shadowUpdates(for: originalRow)(originalRow.post.uri.uriString()) {
        break
      }
    }

    // A sheet must retain its presentation object, and an old cell callback must still use
    // the current snapshot's authoritative server payload.
    initialModels.postState.showingReportView = true
    let callbackPost = capturedOldRow ? originalRow.post : refreshedRow.post
    let currentModels = fixture.coordinator.postModels(for: callbackPost, postID: refreshed.id)
    #expect(currentModels === initialModels)
    #expect(currentModels.postState.showingReportView)
    await currentModels.reconciled()
    #expect(currentModels.postViewModel.isBookmarked == liked)
    #expect(currentModels.postViewModel.isLiked == content.actionBarState.isLiked)
    #expect(currentModels.postViewModel.isReposted == content.actionBarState.isReposted)
    #expect(currentModels.postViewModel.likeUri == refreshedRow.post.viewer?.like)
    #expect(currentModels.postViewModel.repostUri == refreshedRow.post.viewer?.repost)
    #expect(currentModels.postViewModel.likeCount == refreshedRow.post.likeCount)
    #expect(currentModels.postViewModel.repostCount == refreshedRow.post.repostCount)
    #expect(currentModels.postState.currentPost.viewer?.bookmarked == liked)
    #expect(currentModels.postState.currentPost.viewer?.like == refreshedRow.post.viewer?.like)
    #expect(currentModels.postState.currentPost.viewer?.repost == refreshedRow.post.viewer?.repost)
    #expect(currentModels.contextMenuViewModel.post.viewer?.bookmarked == liked)
    #expect(currentModels.contextMenuViewModel.post.viewer?.like == refreshedRow.post.viewer?.like)
    #expect(currentModels.contextMenuViewModel.post.viewer?.repost == refreshedRow.post.viewer?.repost)
  }

  @Test("A changed raw snapshot preserves local unlike and unrepost decisions while the server disagrees")
  func refreshedModelsPreserveLocalDecisions() async throws {
    let fixture = try await Fixture()
    defer { fixture.tearDown() }
    let original = try FeedRowTestPosts.cachedPost(
      likeCount: 2, postKey: "localrefresh", liked: true, reposted: true, repostCount: 2)
    fixture.show([original])
    let row = try #require(fixture.coordinator.nativeRow(forPostID: original.id))
    let models = fixture.coordinator.postModels(for: row.post, postID: original.id)
    await models.reconciled()
    let uri = row.post.uri.uriString()
    await fixture.appState.postShadowManager.setLiked(postUri: uri, isLiked: false)
    await fixture.appState.postShadowManager.setReposted(postUri: uri, isReposted: false)
    let refreshed = try FeedRowTestPosts.cachedPost(
      likeCount: 3, postKey: "localrefresh", liked: true, reposted: true, repostCount: 3)
    fixture.show([refreshed])
    await models.reconciled()
    #expect(!models.postViewModel.isLiked)
    #expect(!models.postViewModel.isReposted)
    #expect(models.postViewModel.likeCount == 2)
    #expect(models.postViewModel.repostCount == 2)
    let shadow = await fixture.appState.postShadowManager.getShadow(forUri: uri)
    #expect(shadow?.likeDecided == true)
    #expect(shadow?.repostDecided == true)
  }

  @Test("The action bar's like reconciles against the feed payload, so an unlike made elsewhere stays")
  func likeKeepsUnlikeMadeElsewhere() async throws {
    let fixture = try await Fixture()
    defer { fixture.tearDown() }
    let post = try FeedRowTestPosts.cachedPost(postKey: "actionbarunlike", liked: true)
    fixture.show([post])
    let row = try #require(fixture.coordinator.nativeRow(forPostID: post.id))
    let uri = row.post.uri.uriString()
    let manager = fixture.appState.postShadowManager
    await manager.setLiked(postUri: uri, isLiked: false)
    for await _ in await fixture.coordinator.shadowUpdates(for: row)(uri) { break }

    // The tap likes the post again from the unliked state the viewer sees. This account cannot
    // write, so the like is refused; the unlike made elsewhere must survive either way.
    fixture.coordinator.actions(for: row).actionBar(row.post).toggleLike()
    let models = try #require(fixture.coordinator.existingPostModels(forURI: uri))
    // The tap's own write and its revert re-decide the shadow, so the outcome alone cannot tell
    // which post the models started from: the feed payload (still liked), not the merged copy.
    #expect(models.contextMenuViewModel.post.viewer?.like != nil)
    await models.reconciled()
    try await Task.sleep(for: .milliseconds(500))
    let merged = await manager.mergeShadow(post: row.post)
    #expect(merged.viewer?.like == nil)
    #expect(!models.postViewModel.isLiked)
  }

  // MARK: - Pruning

  @Test("Live counts, models and the menu target are kept while the post is in the snapshot")
  func pruningFollowsSnapshotPosts() async throws {
    let fixture = try await Fixture()
    defer { fixture.tearDown() }
    let post = try FeedRowTestPosts.cachedPost(postKey: "pruning")
    fixture.show([post])
    let row = try #require(fixture.coordinator.nativeRow(forPostID: post.id))
    let uri = row.post.uri.uriString()
    for await _ in await fixture.coordinator.shadowUpdates(for: row)(uri) { break }
    _ = fixture.coordinator.actions(for: row).optionsMenu(row.post)
    let models = try #require(fixture.coordinator.existingPostModels(forURI: uri))
    #expect(fixture.coordinator.activeMenuModels === models)
    #expect(fixture.coordinator.mergedPost(forURI: uri) != nil)

    // A settings change empties the decision cache; the next applied snapshot still holds the post.
    fixture.appState.preferencesManager.hideVerificationBadges = true
    fixture.show([post])
    #expect(fixture.coordinator.mergedPost(forURI: uri) != nil)
    #expect(fixture.coordinator.existingPostModels(forURI: uri) === models)
    #expect(fixture.coordinator.activeMenuModels === models)

    // Once the post leaves the snapshot, all three go.
    fixture.show([])
    #expect(fixture.coordinator.mergedPost(forURI: uri) == nil)
    #expect(fixture.coordinator.existingPostModels(forURI: uri) == nil)
    #expect(fixture.coordinator.activeMenuModels == nil)
  }

  // MARK: - Settings

  @Test("A snapshot whose settings inputs did not change does not rebuild the settings")
  func unchangedSettingsAreNotRebuilt() async throws {
    let fixture = try await Fixture()
    defer { fixture.tearDown() }
    let post = try FeedRowTestPosts.cachedPost()
    fixture.show([post])
    let resolved = fixture.coordinator.settingsResolutionCount
    fixture.show([post])
    fixture.show([post])
    #expect(fixture.coordinator.settingsResolutionCount == resolved)
    #expect(fixture.coordinator.nativeRow(forPostID: post.id) != nil)

    fixture.appState.preferencesManager.hideVerificationBadges = true
    fixture.show([post])
    #expect(fixture.coordinator.settingsResolutionCount == resolved + 1)
  }

  // MARK: - Width

  @Test("A reported cell width is used for later layouts and requests one reconfigure")
  func reportedWidthRequestsOneReconfigure() async throws {
    let fixture = try await Fixture()
    defer { fixture.tearDown() }
    let post = try FeedRowTestPosts.cachedPost()
    fixture.show([post])
    let collectionView = UICollectionView(
      frame: CGRect(x: 0, y: 0, width: 402, height: 800), collectionViewLayout: UICollectionViewFlowLayout())
    fixture.coordinator.collectionView = collectionView
    var requests = 0
    fixture.coordinator.onNeedsReconfigure = { requests += 1 }
    let row = try #require(fixture.coordinator.nativeRow(forPostID: post.id))
    let actions = fixture.coordinator.actions(for: row)

    actions.layoutWidthChanged(row.post, 390)
    #expect(requests == 1)
    #expect(fixture.coordinator.layoutWidth(forBoundsWidth: 402) == 390)
    #expect(fixture.coordinator.takeReconfigureRequest(postID: post.id))

    // The same report again (its reconfigure already asked for) is not a new request.
    actions.layoutWidthChanged(row.post, 390)
    #expect(requests == 1)
    #expect(!fixture.coordinator.takeReconfigureRequest(postID: post.id))
    #expect(fixture.coordinator.layoutWidth(forBoundsWidth: 402) == 390)

    // Under new bounds the same width is a new report, and is asked for again.
    collectionView.frame.size.width = 500
    actions.layoutWidthChanged(row.post, 390)
    #expect(requests == 2)
    #expect(fixture.coordinator.takeReconfigureRequest(postID: post.id))
    #expect(fixture.coordinator.layoutWidth(forBoundsWidth: 500) == 390)
  }

  @Test("Alternating width reports under the same geometry do not loop reconfigures")
  func alternatingWidthReportsDoNotLoop() async throws {
    let fixture = try await Fixture()
    defer { fixture.tearDown() }
    let post = try FeedRowTestPosts.cachedPost()
    fixture.show([post])
    let collectionView = UICollectionView(
      frame: CGRect(x: 0, y: 0, width: 932, height: 430), collectionViewLayout: UICollectionViewFlowLayout())
    fixture.coordinator.collectionView = collectionView
    var requests = 0
    fixture.coordinator.onNeedsReconfigure = { requests += 1 }
    let row = try #require(fixture.coordinator.nativeRow(forPostID: post.id))
    let actions = fixture.coordinator.actions(for: row)

    actions.layoutWidthChanged(row.post, 814)
    #expect(requests == 1)
    #expect(fixture.coordinator.takeReconfigureRequest(postID: post.id))

    actions.layoutWidthChanged(row.post, 932)
    #expect(requests == 2)
    #expect(fixture.coordinator.takeReconfigureRequest(postID: post.id))

    // Alternating back to a previously requested width under the same geometry must stop.
    actions.layoutWidthChanged(row.post, 814)
    #expect(requests == 2)
    #expect(!fixture.coordinator.takeReconfigureRequest(postID: post.id))
    actions.layoutWidthChanged(row.post, 932)
    #expect(requests == 2)
    #expect(!fixture.coordinator.takeReconfigureRequest(postID: post.id))
  }

  @Test("Layout width subtracts horizontal safe-area insets")
  func layoutWidthSubtractsHorizontalSafeArea() async throws {
    let fixture = try await Fixture()
    defer { fixture.tearDown() }
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 932, height: 430)
    let controller = UIViewController()
    controller.additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: 59, bottom: 0, right: 59)
    let collectionView = UICollectionView(
      frame: controller.view.bounds, collectionViewLayout: UICollectionViewFlowLayout())
    collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    controller.view.addSubview(collectionView)
    window.rootViewController = controller
    window.isHidden = false
    defer {
      window.isHidden = true
      window.rootViewController = nil
    }
    window.layoutIfNeeded()

    fixture.coordinator.collectionView = collectionView
    #expect(fixture.coordinator.layoutWidth(forBoundsWidth: 932) == 814)
  }

  // MARK: - Presentation Host

  @Test("The presentation host sits in the window at zero size, hidden from VoiceOver and touches")
  func presentationHostIsInvisible() async throws {
    let fixture = try await Fixture()
    defer { fixture.tearDown() }
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 402, height: 800)
    let controller = UIViewController()
    window.rootViewController = controller
    window.isHidden = false
    defer {
      window.isHidden = true
      window.rootViewController = nil
    }
    fixture.coordinator.installPresentationHost(in: controller)
    window.layoutIfNeeded()

    let host = try #require(controller.children.compactMap { $0 as? UIHostingController<AnyView> }.first)
    #expect(host.view.window === window)
    #expect(host.view.superview === controller.view)
    #expect(host.view.frame.size == .zero)
    #expect(host.view.accessibilityElementsHidden)
    #expect(!host.view.isAccessibilityElement)
    #expect(!host.view.isUserInteractionEnabled)
  }

  // MARK: - Live Counts

  @Test("The merged post stream finishes when its source finishes")
  func mergedStreamFinishesWithSource() async throws {
    let post = try FeedRowTestPosts.cachedPost().feedViewPost.post
    let (source, continuation) = AsyncStream<Int>.makeStream()
    let merged = NativeFeedRowCoordinator.mergedPosts(of: source, merge: { post }, onMerged: { _ in true })
    continuation.yield(1)
    continuation.yield(2)
    continuation.finish()
    let received = await Self.withTimeout {
      var count = 0
      for await element in merged where element.uri == post.uri { count += 1 }
      return count
    }
    #expect(received == 2)
  }

  @Test("The merged post stream stops listening to its source when the consumer stops")
  func mergedStreamCancelsSource() async throws {
    let post = try FeedRowTestPosts.cachedPost().feedViewPost.post
    let (source, continuation) = AsyncStream<Int>.makeStream()
    let (terminations, terminated) = AsyncStream<Void>.makeStream()
    continuation.onTermination = { _ in
      terminated.yield()
      terminated.finish()
    }
    let merged = NativeFeedRowCoordinator.mergedPosts(of: source, merge: { post }, onMerged: { _ in true })
    let consumer = Task {
      for await _ in merged {}
    }
    continuation.yield(1)
    consumer.cancel()
    let sourceTerminated = await Self.withTimeout {
      for await _ in terminations { return true }
      return false
    }
    #expect(sourceTerminated == true)
  }

  // MARK: - Phase 2 Native Embeds & Reposts

  @Test("Coordinator resolves native content and layout for reposts, image grids, links, quotes, and recordWithMedia")
  func resolvesPhase2NativeContent() async throws {
    let fixture = try await Fixture()
    defer { fixture.tearDown() }
    let repost = try FeedRowTestPosts.cachedPost(text: "reposted", asRepost: true, postKey: "p2-repost")
    let images = try FeedRowTestPosts.cachedPost(
      text: "photos", embed: FeedRowTestPosts.imagesEmbed(count: 4), postKey: "p2-images")
    let external = try FeedRowTestPosts.cachedPost(
      text: "article", embed: FeedRowTestPosts.externalEmbed(), postKey: "p2-link")
    let quote = try FeedRowTestPosts.cachedPost(
      text: "quote", embed: try FeedRowTestPosts.quoteEmbed(withImage: true), postKey: "p2-quote")
    let rwm = try FeedRowTestPosts.cachedPost(
      text: "both", embed: try FeedRowTestPosts.recordWithMediaEmbed(imageCount: 2), postKey: "p2-rwm")
    let video = try FeedRowTestPosts.cachedPost(
      text: "video", embed: FeedRowTestPosts.videoEmbed(), postKey: "p2-video")
    fixture.show([repost, images, external, quote, rwm, video])

    let repostRow = try #require(fixture.coordinator.nativeRow(forPostID: repost.id))
    let repostContent = try #require(fixture.coordinator.content(for: repostRow, width: 402))
    #expect(repostContent.repost != nil)
    #expect(repostContent.layout.repostBannerFrame != nil)

    let imagesRow = try #require(fixture.coordinator.nativeRow(forPostID: images.id))
    let imagesContent = try #require(fixture.coordinator.content(for: imagesRow, width: 402))
    if case .images(let img)? = imagesContent.embed { #expect(img.images.count == 4) }
    else { Issue.record("Expected native images embed") }

    let linkRow = try #require(fixture.coordinator.nativeRow(forPostID: external.id))
    let linkContent = try #require(fixture.coordinator.content(for: linkRow, width: 402))
    if case .external(let ext)? = linkContent.embed { #expect(ext.authority == "example.com") }
    else { Issue.record("Expected native external embed") }

    let quoteRow = try #require(fixture.coordinator.nativeRow(forPostID: quote.id))
    let quoteContent = try #require(fixture.coordinator.content(for: quoteRow, width: 402))
    if case .quote(let q)? = quoteContent.embed { #expect(q.images?.images.count == 1) }
    else { Issue.record("Expected native quote embed") }

    let rwmRow = try #require(fixture.coordinator.nativeRow(forPostID: rwm.id))
    let rwmContent = try #require(fixture.coordinator.content(for: rwmRow, width: 402))
    if case .recordWithMedia(let m, _)? = rwmContent.embed { #expect(m.images.count == 2) }
    else { Issue.record("Expected native recordWithMedia embed") }

    let reply = try FeedRowTestPosts.cachedPost(text: "native reply", langs: ["en"], asReply: true, postKey: "p2-reply")
    let deepReply = try FeedRowTestPosts.cachedPost(
      text: "deep reply", langs: ["en"], asReply: true, replyWithGrandparent: true, postKey: "p2-deep")
    fixture.show([reply, deepReply, video])

    let replyRow = try #require(fixture.coordinator.nativeRow(forPostID: reply.id))
    let replyContent = try #require(fixture.coordinator.content(for: replyRow, width: 402))
    #expect(replyContent.parentPost != nil)
    #expect(replyContent.layout.parentPostLayout != nil)
    #expect(replyContent.layout.threadLineFrame != nil)

    let deepRow = try #require(fixture.coordinator.nativeRow(forPostID: deepReply.id))
    let deepContent = try #require(fixture.coordinator.content(for: deepRow, width: 402))
    #expect(deepContent.parentPost?.replyIndicator?.targetHandle == "grandparent.test")
    #expect(deepContent.layout.parentPostLayout?.replyIndicatorFrame != nil)

    let videoRow = try #require(fixture.coordinator.nativeRow(forPostID: video.id))
    #expect(videoRow.cellArchetype == .video)
    let videoContent = try #require(fixture.coordinator.content(for: videoRow, width: 402))
    if case .video(let vid)? = videoContent.embed, case .video(let vidFrame)? = videoContent.layout.embedLayout {
      #expect(!vid.isGif)
      #expect(vidFrame.width > 0 && vidFrame.height > 0)
    } else {
      Issue.record("Expected native video embed and layout")
    }
    let videoPrefetches = NativeFeedRowCoordinator.imagePrefetchRequests(
      for: videoRow, layout: videoContent.layout, scale: 3)
    #expect(videoPrefetches.contains { $0.url?.absoluteString == "https://video.example.test/thumb.jpg" })

    let gallery = try FeedRowTestPosts.cachedPost(
      text: "gallery", langs: ["en"], embed: FeedRowTestPosts.galleryEmbed(count: 6), postKey: "p2-gallery")
    fixture.show([gallery])
    let galleryRow = try #require(fixture.coordinator.nativeRow(forPostID: gallery.id))
    #expect(galleryRow.cellArchetype == .gallery)
    let galleryContent = try #require(fixture.coordinator.content(for: galleryRow, width: 402))
    if case .galleryCarousel(let g)? = galleryContent.embed,
       case .galleryCarousel(let gFrame)? = galleryContent.layout.embedLayout {
      #expect(g.images.count == 6)
      #expect(gFrame.height == FeedPostGalleryCarouselView.compactCarouselHeight)
    } else {
      Issue.record("Expected native gallery carousel embed and layout")
    }
    let galleryPrefetches = NativeFeedRowCoordinator.imagePrefetchRequests(
      for: galleryRow, layout: galleryContent.layout, scale: 3)
    #expect(galleryPrefetches.contains { $0.url?.absoluteString == "https://cdn.example.test/gallery-thumb-0.jpg" })
    #expect(galleryPrefetches.contains { $0.url?.absoluteString == "https://cdn.example.test/gallery-thumb-3.jpg" })
    }

    @Test("Translate from shows the translation in the same row, and Show original goes back")
    func translatesInPlace() async throws {
      let fixture = try await Fixture(translate: { text, _, _ in "Hello. \(text.count)" })
      defer { fixture.tearDown() }
      let french = "Bonjour tout le monde, je suis très content de vous retrouver ce matin."
      let first = try FeedRowTestPosts.cachedPost(text: french, langs: ["fr"], postKey: "fr-1")
      let second = try FeedRowTestPosts.cachedPost(text: french + " Encore.", langs: ["fr"], postKey: "fr-2")
      fixture.show([first, second])
      let coordinator = fixture.coordinator
      let row = try #require(coordinator.nativeRow(forPostID: first.id))
      let untouched = try #require(coordinator.content(for: row, width: 402))
      #expect(untouched.languageLine?.isButton == true)
      #expect(untouched.languageLine?.attributedText.string.contains("French") == true)

      let translate = try #require(coordinator.actions(for: row).translateForRow)
      translate(first.id, .main)
      try await waitUntil {
        coordinator.content(for: row, width: 402)?.languageLine?.translatedText != nil
      }
      #expect(coordinator.takeReconfigureRequest(postID: first.id))
      #expect(!coordinator.takeReconfigureRequest(postID: second.id))
      #expect(coordinator.nativeRow(forPostID: first.id) != nil, "the row must stay in UIKit")

      let translated = try #require(coordinator.content(for: row, width: 402))
      #expect(translated.text.string == "Hello. \(french.count)")
      #expect(translated.languageLine?.originalText?.string == french)
      #expect(translated.languageLine?.accessibilityLabel == "Show original")
      #expect(
        (translated.layout.languageLineFrame?.height ?? 0) > (untouched.layout.languageLineFrame?.height ?? 0))
      let other = try #require(coordinator.nativeRow(forPostID: second.id))
      #expect(coordinator.content(for: other, width: 402)?.languageLine?.translatedText == nil)

      // Another snapshot that holds the post keeps its translation.
      fixture.show([first, second])
      #expect(coordinator.content(for: row, width: 402)?.languageLine?.translatedText != nil)

      translate(first.id, .main)
      let original = try #require(coordinator.content(for: row, width: 402))
      #expect(original.text.string == untouched.text.string)
      #expect(original.layout.height == untouched.layout.height)
    }

    @Test("A translation that fails says why under the button, and leaving the feed forgets it")
    func translationFailure() async throws {
      let fixture = try await Fixture(translate: { _, _, _ in throw URLError(.unknown) })
      defer { fixture.tearDown() }
      let post = try FeedRowTestPosts.cachedPost(
        text: "Bonjour tout le monde, je suis très content de vous retrouver ce matin.", langs: ["fr"],
        postKey: "fr-failed")
      fixture.show([post])
      let coordinator = fixture.coordinator
      let row = try #require(coordinator.nativeRow(forPostID: post.id))
      let before = try #require(coordinator.content(for: row, width: 402))
      let translate = try #require(coordinator.actions(for: row).translateForRow)
      translate(post.id, .main)
      try await waitUntil { coordinator.content(for: row, width: 402)?.languageLine?.failure != nil }
      let failed = try #require(coordinator.content(for: row, width: 402))
      #expect(failed.text.string == before.text.string)
      #expect(failed.languageLine?.isButton == true, "another tap tries again")
      #expect((failed.layout.languageLineFrame?.height ?? 0) > (before.layout.languageLineFrame?.height ?? 0))

      fixture.show([])
      fixture.show([post])
      #expect(coordinator.content(for: row, width: 402)?.languageLine?.failure == nil)
    }

    @Test("A failed translation can be tried from another language, and trying again keeps that language")
    func translationFromAnotherLanguage() async throws {
      var sources: [String] = []
      let fixture = try await Fixture(translate: { text, source, _ in
        sources.append(source.languageCode?.identifier ?? "")
        guard sources.count > 2 else { throw URLError(.unknown) }
        return "Hello. \(text.count)"
      })
      defer { fixture.tearDown() }
      let text = "Bonjour tout le monde, je suis très content de vous retrouver ce matin."
      let post = try FeedRowTestPosts.cachedPost(text: text, langs: ["fr", "es"], postKey: "fr-es")
      fixture.show([post])
      let coordinator = fixture.coordinator
      let row = try #require(coordinator.nativeRow(forPostID: post.id))
      let actions = coordinator.actions(for: row)
      let translate = try #require(actions.translateForRow)
      let languages = try #require(actions.translationLanguagesForRow)
      func line() -> NativeFeedRowLanguageLineContent? { coordinator.content(for: row, width: 402)?.languageLine }

      translate(post.id, .main)
      try await waitUntil { line()?.failure != nil }

      let choices = languages(post.id, .main)
      let names = ["fr", "es"].map { Post.languageName(for: Locale.Language(identifier: $0), locale: .current) }
      #expect(Set(choices.map(\.title)) == Set(names))
      #expect(languages("missing", .main).isEmpty)

      let key = FeedPostTranslator.Key(postID: post.id, section: .main)
      coordinator.translate(key, from: Locale.Language(identifier: "es"))
      try await waitUntil { sources.count == 2 && line()?.failure != nil }
      #expect(line()?.attributedText.string.contains(names[1]) == true)

      translate(post.id, .main)
      try await waitUntil { line()?.translatedText != nil }
      #expect(sources == ["fr", "es", "es"])
      #expect(line()?.attributedText.string.contains(names[1]) == true)
      #expect(line()?.failure == nil)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
      for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
      #expect(condition())
    }

  @Test("Pronouns, reposted replies, and quoted web link cards resolve natively with sized image prefetches")
  func expandedNativeCoverageAndImagePrefetch() async throws {
    let fixture = try await Fixture()
    defer { fixture.tearDown() }

    let pronounsPost = try FeedRowTestPosts.cachedPost(
      text: "hello pronouns", langs: ["en"], pronouns: "they/them", postKey: "exp-pronouns")
    let repostedReply = try FeedRowTestPosts.cachedPost(
      text: "reposted reply", langs: ["en"], asReply: true, asRepost: true, postKey: "exp-rt-reply")
    let quotedExternal = try FeedRowTestPosts.cachedPost(
      text: "check this link", langs: ["en"], embed: try FeedRowTestPosts.quoteEmbed(withExternal: true),
      postKey: "exp-q-ext")
    let imagesPost = try FeedRowTestPosts.cachedPost(
      text: "photos", langs: ["en"], embed: FeedRowTestPosts.imagesEmbed(count: 2), postKey: "exp-imgs")
    fixture.show([pronounsPost, repostedReply, quotedExternal, imagesPost])

    let pRow = try #require(fixture.coordinator.nativeRow(forPostID: pronounsPost.id))
    let pContent = try #require(fixture.coordinator.content(for: pRow, width: 402))
    #expect(pContent.pronouns == "they/them")
    #expect(pContent.layout.pronounsFrame != nil)

    let rtRow = try #require(fixture.coordinator.nativeRow(forPostID: repostedReply.id))
    let rtContent = try #require(fixture.coordinator.content(for: rtRow, width: 402))
    #expect(rtContent.repost != nil)
    #expect(rtContent.parentPost == nil)
    #expect(rtContent.replyIndicator?.targetHandle == "parent.test")
    #expect(rtContent.layout.replyIndicatorFrame != nil)

    let qRow = try #require(fixture.coordinator.nativeRow(forPostID: quotedExternal.id))
    let qContent = try #require(fixture.coordinator.content(for: qRow, width: 402))
    if case .quote(let q)? = qContent.embed, case .quote(let qLayout)? = qContent.layout.embedLayout {
      #expect(q.external?.authority == "example.org")
      #expect(qLayout.externalLayout != nil)
    } else {
      Issue.record("Expected native quote with nested external embed")
    }
    let qRequests = NativeFeedRowCoordinator.imagePrefetchRequests(
      for: qRow, layout: qContent.layout, scale: 3)
    #expect(qRequests.contains { $0.url?.absoluteString == "https://cdn.example.test/quoted-link-thumb.jpg" })

    let imgRow = try #require(fixture.coordinator.nativeRow(forPostID: imagesPost.id))
    let imgContent = try #require(fixture.coordinator.content(for: imgRow, width: 402))
    let imgRequests = NativeFeedRowCoordinator.imagePrefetchRequests(
      for: imgRow, layout: imgContent.layout, scale: 3)
    #expect(imgRequests.count >= 2)
      #expect(imgRequests.allSatisfy { !$0.processors.isEmpty || $0.thumbnail != nil })
  }

  @Test("A prefetched cell receives engagement changes when it is about to display")
  func prefetchedCellRefreshesEngagementOnDisplay() async throws {
    let fixture = try await Fixture()
    defer { fixture.tearDown() }
    let post = try FeedRowTestPosts.cachedPost(likeCount: 4, postKey: "prefetched", liked: false)
    fixture.show([post])
    let row = try #require(fixture.coordinator.nativeRow(forPostID: post.id))
    let content = try #require(fixture.coordinator.content(for: row, width: 402))
    let typography = try #require(fixture.coordinator.typography)
    let cell = NativeFeedPostCell(frame: .zero)
    cell.configure(content, typography: typography, actions: fixture.coordinator.actions(for: row),
                   shadowUpdates: nil)
    let like = try #require(cell.actionBarForTesting.subviews.first { $0.accessibilityIdentifier == "likeButton" })
    #expect(like.accessibilityLabel == "Like, 4 likes")

    let manager = fixture.appState.postShadowManager
    await manager.setLiked(postUri: row.postURIString, isLiked: true)
    await manager.setReposted(postUri: row.postURIString, isReposted: true)
    fixture.coordinator.refreshActionBars(for: cell)

    #expect(like.accessibilityLabel == "Unlike, 5 likes")
    let repost = try #require(cell.actionBarForTesting.subviews.first { $0.accessibilityIdentifier == "repostButton" })
    #expect(repost.accessibilityLabel?.hasPrefix("Remove Repost") == true)
  }

  @Test("Frame-0 content reads synchronous shadow state and RowTime stays cached for older posts")
  func synchronousShadowAndOlderRowTimeCaching() async throws {
    let fixture = try await Fixture()
    defer { fixture.tearDown() }

    let post = try FeedRowTestPosts.cachedPost(likeCount: 4, postKey: "syncshadow", liked: false)
    fixture.show([post])
    let row = try #require(fixture.coordinator.nativeRow(forPostID: post.id))
    let uri = row.postURIString

    await fixture.appState.postShadowManager.setLiked(postUri: uri, isLiked: true)
    let content = try #require(fixture.coordinator.content(for: row, width: 402))
    #expect(content.actionBarState.isLiked)
    #expect(content.actionBarState.likeCount == 5)
    for await _ in await fixture.coordinator.shadowUpdates(for: row)(uri) { break }
    await fixture.appState.postShadowManager.removeShadow(forUri: uri)
    let refreshed = try #require(fixture.coordinator.content(for: row, width: 402))
    #expect(!refreshed.actionBarState.isLiked)
    #expect(refreshed.actionBarState.likeCount == 4)

    // Older posts (>= 23h) cache RowTime across repeated scroll checks instead of reformatting.
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    let threeDaysAgo = now.addingTimeInterval(-3 * 86_400 - 3600 * 5)
    let rowTime = NativeFeedRowPreparation.RowTime(createdAt: threeDaysAgo, now: now)
    #expect(rowTime.isStillValid(for: threeDaysAgo, at: now.addingTimeInterval(30)))
    #expect(rowTime.isStillValid(for: threeDaysAgo, at: now.addingTimeInterval(600)))
  }

  @Test("Parent-post models preserve and upgrade allowsThreadSummary across action-bar and menu reuse")
  func parentPostModelPreservesThreadSummaryCapability() async throws {
    let fixture = try await Fixture()
    defer { fixture.tearDown() }

    let reply = try FeedRowTestPosts.cachedPost(
      text: "child reply", langs: ["en"], asReply: true, postKey: "parentcap")
    fixture.show([reply])
    let row = try #require(fixture.coordinator.nativeRow(forPostID: reply.id))
    let parentPost = try #require(row.parentPost?.post)

    // Action-bar path (`isParentPost: false` default) on a parent post still derives parent role.
    let fromActionBar = fixture.coordinator.postModels(for: parentPost, postID: reply.id)
    #expect(fromActionBar.allowsThreadSummary == true)
    #expect(fromActionBar.contextMenuViewModel.allowsThreadSummary == true)

    // A standalone post model cached with `allowsThreadSummary: false` upgrades when later
    // accessed with `isParentPost: true` (e.g. same URI appearing as a parent in another row).
    let standalone = try FeedRowTestPosts.cachedPost(
      text: "standalone parent", langs: ["en"], postKey: "standalone-cap", replyCount: 3)
    fixture.show([standalone])
    let standaloneRow = try #require(fixture.coordinator.nativeRow(forPostID: standalone.id))
    let initial = fixture.coordinator.postModels(for: standaloneRow.post, postID: standalone.id, isParentPost: false)
    #expect(initial.allowsThreadSummary == false)
    #expect(initial.contextMenuViewModel.allowsThreadSummary == false)

    let upgraded = fixture.coordinator.postModels(for: standaloneRow.post, postID: standalone.id, isParentPost: true)
    #expect(upgraded === initial)
    #expect(upgraded.allowsThreadSummary == true)
    #expect(upgraded.contextMenuViewModel.allowsThreadSummary == true)
    await upgraded.reconciled()
    #expect(upgraded.contextMenuViewModel.allowsThreadSummary == true)
  }

  /// `operation`'s result, or `nil` if it has not finished within two seconds, so a stream that
  /// never ends fails the test instead of hanging it.
  private static func withTimeout<Result: Sendable>(
    _ operation: @escaping @Sendable () async -> Result
  ) async -> Result? {
    await withTaskGroup(of: Result?.self) { group in
      group.addTask { await operation() }
      group.addTask {
        try? await Task.sleep(for: .seconds(2))
        return nil
      }
      let first = await group.next() ?? nil
      group.cancelAll()
      return first
    }
  }
}
#endif
