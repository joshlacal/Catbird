//
//  PostListCollectionController.swift
//  Catbird
//
//  Recycling post lists with stable identity, native swipe actions and bounded prefetch.
//

import Foundation
import Petrel
import SwiftUI

#if os(iOS)
import UIKit
#endif

/// Keep every model behind the existing immutable box, including bookmark payloads.
enum PostListEntry: Hashable, Identifiable, Sendable {
  case post(EquatableBox<AppBskyFeedDefs.PostView>)
  case feedPost(EquatableBox<AppBskyFeedDefs.FeedViewPost>)
  case bookmark(EquatableBox<AppBskyBookmarkDefs.BookmarkView>)

  var id: String {
    switch self {
    case .post(let box): box.value.uri.uriString()
    case .feedPost(let box): box.value.id
    case .bookmark(let box): box.value.subject.uri.uriString()
    }
  }

  static func == (lhs: Self, rhs: Self) -> Bool {
    switch (lhs, rhs) {
    case (.post(let a), .post(let b)): a == b
    case (.feedPost(let a), .feedPost(let b)): a == b
    case (.bookmark(let a), .bookmark(let b)): a == b
    default: false
    }
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(id)
  }
}

enum PostListFooterState: Equatable, Sendable {
  case hidden
  case loading
  case failed
  case end
}

struct PostListPaginationFooterView: View {
  let state: PostListFooterState
  let onRetry: @MainActor () -> Void

  var body: some View {
    switch state {
    case .loading:
      ProgressView()
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .accessibilityLabel("Loading more posts")
    case .failed:
      VStack(spacing: 8) {
        Text("Couldn’t load more posts.")
          .appFont(AppTextRole.subheadline)
          .foregroundStyle(.secondary)
          .multilineTextAlignment(.center)
        Button("Try Again", action: onRetry)
          .buttonStyle(.catbird(.tonal))
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, 16)
    case .end, .hidden:
      EmptyView()
    }
  }
}

#if os(iOS)

@MainActor
final class PostListCollectionController: UIViewController, UICollectionViewDelegate, UICollectionViewDataSourcePrefetching {
  private enum Section: Hashable {
    /// The only section; with a pinned header, the one above it, holding `headerView`.
    case main
    /// With a pinned header: the section under it, holding rows, `emptyView` and the footer.
    case content
  }
  private enum Item: Hashable {
    case header
    case row(String)
    case empty
    case footer
  }

  private struct SlotPresence: Equatable {
    var hasHeader = false
    var hasPinnedHeader = false
    var hasEmpty = false
    var hasFooter = false
  }

  private(set) var collectionView: UICollectionView!
  private var dataSource: UICollectionViewDiffableDataSource<Section, Item>!
  private(set) var entries: [PostListEntry] = []
  private var entriesByID: [String: PostListEntry] = [:]
  private var entryIndicesByID: [String: Int] = [:]
  private var previousEntriesByID: [String: PostListEntry] = [:]
  private var previousFooterState: PostListFooterState = .hidden
  private var appliedSlotPresence = SlotPresence()
  private var hasAppliedInitialSnapshot = false
  private var needsRowReconfiguration = false
  private(set) var snapshotRevision = 0
  /// A snapshot held back while the list is pulled past its top; see `applySnapshot`.
  private var deferredSnapshot: (animated: Bool, pending: Bool) = (false, false)

  private let headerSlot = PostListSlotState()
  private let pinnedHeaderSlot = PostListSlotState()
  private let emptySlot = PostListSlotState()
  private let footerSlot = PostListSlotState()
    private var hasSyncedSlotEnvironments = false

    private var pendingHeaderView: AnyView?

    var headerView: AnyView? {
      get { pendingHeaderView ?? headerSlot.untrackedContent }
      set {
        // Keep structural changes immediate. Coalesce content updates outside SwiftUI's
        // update pass so UIKit cannot resize the cell before we capture its anchor.
        if isApplyingSwiftUIUpdate, headerSlot.hasContent, !isHeaderPinned, let newValue {
          let scheduled = pendingHeaderView != nil
          pendingHeaderView = newValue
          guard !scheduled else { return }
          Task { @MainActor [weak self] in
            guard let self, let header = self.pendingHeaderView else { return }
            self.headerView = header
          }
          return
        }
        pendingHeaderView = nil
        applyHeaderView(newValue)
      }
    }

    private func applyHeaderView(_ header: AnyView?) {
      guard header != nil, headerSlot.hasContent, !isHeaderPinned, pendingScrollOffset == nil,
        !CollectionViewCellResizeAnchor.isPerformingResize,
        let collectionView, let path = dataSource?.indexPath(for: .header),
        let cell = collectionView.cellForItem(at: path)
      else {
        headerSlot.updateContent(header)
        return
      }
      let offset = collectionView.contentOffset
      let anchor = (offset: offset, viewportY: cell.frame.minY - offset.y)
      CollectionViewCellResizeAnchor.performTopAnchoredResize(in: collectionView, for: cell, anchor: anchor) {
        self.headerSlot.updateContent(header)
      }
    }

  /// A header that scrolls with the content until it reaches the navigation bar, then
  /// stays pinned under it (the profile tab picker). Lists without one keep one section.
  var pinnedHeaderView: AnyView? {
      get { pinnedHeaderSlot.untrackedContent }
    set { pinnedHeaderSlot.updateContent(newValue) }
  }
  var rowViewBuilder: ((PostListEntry) -> AnyView)?
  var emptyView: AnyView? {
      get { emptySlot.untrackedContent }
    set { emptySlot.updateContent(newValue) }
  }
  var footerView: AnyView? {
      get { footerSlot.untrackedContent }
    set { footerSlot.updateContent(newValue) }
  }
  var hostingEnvironment = EnvironmentValues() {
    didSet {
        let rowEnvironmentChanged = PostListSlotState.rowEnvironmentDiffers(oldValue, hostingEnvironment)
        if rowEnvironmentChanged { needsRowReconfiguration = true }
        if !hasSyncedSlotEnvironments || rowEnvironmentChanged
          || PostListSlotState.slotEnvironmentDiffers(oldValue, hostingEnvironment)
        {
          syncSlotEnvironments()
        }
    }
  }
  var appState: AppState? {
    didSet {
      if oldValue !== appState {
        needsRowReconfiguration = true
        syncSlotAppState()
        syncSlotEnvironments()
        bindThemeObserver()
      }
    }
  }
    var sceneContext: SceneNavigationContext? {
      didSet {
        if oldValue !== sceneContext {
          needsRowReconfiguration = true
          syncSlotAppState()
        }
      }
    }
    var appStateManager: AppStateManager? {
      didSet {
        if oldValue !== appStateManager {
          needsRowReconfiguration = true
          syncSlotAppState()
        }
      }
    }
  private var themeObserver: UIKitStateObserver<ThemeManager>?
    private var shellEnvObserver: UIKitStateObserver<CatbirdShellEnvironment>?
    var shellEnvironment: CatbirdShellEnvironment? {
      didSet {
        guard oldValue !== shellEnvironment else { return }
        bindShellEnvironmentObserver()
        if let shellEnvironment {
          applyShellEnvironment(shellEnvironment)
        }
      }
    }
  var hasMore = false
  var isLoadingMore = false
  var footerState: PostListFooterState = .hidden
  var onRefresh: (@MainActor () async -> Void)?
  var onLoadMore: (@MainActor () async -> Void)?
  var onRemoveBookmark: (@MainActor (AppBskyBookmarkDefs.BookmarkView) async -> Bool)?
  var onScrollOffsetChanged: ((CGFloat) -> Void)?
  var isScrollsToTop = true {
    didSet { collectionView?.scrollsToTop = isScrollsToTop }
  }

  private var refreshTask: Task<Void, Never>?
  private var loadMoreTask: Task<Void, Never>?
  private var prefetchTasks: [String: Task<Void, Never>] = [:]
  private let loadMorePrefetchThreshold = 5
  private var scrollPositionKey: String?
  private var scrollPositionScope: String?
  private var savedOffsets: [String: CGFloat] = [:]
  private var scrollToTopRequestID = 0
    private var scrollToPinnedHeaderRequestID = 0
  private var pendingScrollOffset: CGFloat?
  private var animatePendingScroll = false
  /// Set while SwiftUI updates this controller. A scroll report made then (a restored
  /// offset, or UIKit clamping the offset to new content) would write SwiftUI state during
  /// its view update, so it waits for this controller's next layout pass instead.
  private var isApplyingSwiftUIUpdate = false
  private var needsScrollReport = false
  /// Whether the pinned header is at its pin line, under the bars.
  private(set) var isHeaderPinned = false
  /// The pin offset and the bounds size at the end of the last layout pass.
  private var laidOutPinOffset: CGFloat?
  private var laidOutSize: CGSize = .zero
    /// The first row that starts below the pin line, and how far below it, when the list last
    /// scrolled.
    private var readersPlace: (item: Item, distance: CGFloat)?
  /// The bars' height the pinned header views were last given.
  private var pinnedHeaderBarHeight: CGFloat = 0
  /// Lets the first row (a profile banner) sit under a transparent navigation
  /// bar instead of below it, where UIKit's automatic top inset would put it.
  var extendsUnderTopBar = false {
    didSet {
      guard extendsUnderTopBar != oldValue, isViewLoaded else { return }
      applyContentInsetBehavior()
    }
  }
    /// Alias matching the direct UIKit configuration contract.
    var extendingUnderTopBar: Bool {
      get { extendsUnderTopBar }
      set { extendsUnderTopBar = newValue }
    }
  /// Refreshes when a person pulls the first row (a stretchy banner) down past
  /// `FlexibleHeaderGeometry.refreshPullDistance` and lets go, instead of through a
  /// `UIRefreshControl`, whose inset holds the list down and the banner stretched
  /// while it runs. The banner draws its own refresh indicator.
  var refreshesFromHeaderPull = false {
    didSet {
      guard refreshesFromHeaderPull != oldValue, isViewLoaded else { return }
      applyRefreshStyle()
    }
  }
    /// Alias matching the direct UIKit configuration contract.
    var refreshingFromHeaderPull: Bool {
      get { refreshesFromHeaderPull }
      set { refreshesFromHeaderPull = newValue }
    }

  isolated deinit {
    themeObserver?.stopObserving()
      shellEnvObserver?.stopObserving()
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .clear
    setupCollectionView()
      setContentScrollView(collectionView, for: .all)
    setupDataSource()
    bindThemeObserver()
      bindShellEnvironmentObserver()
    syncSlotAppState()
    syncSlotEnvironments()
    applySnapshot()
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    guard needsScrollReport, !isApplyingSwiftUIUpdate, let collectionView else { return }
    needsScrollReport = false
    onScrollOffsetChanged?(collectionView.contentOffset.y + collectionView.adjustedContentInset.top)
  }

  override func viewSafeAreaInsetsDidChange() {
    super.viewSafeAreaInsetsDidChange()
    if extendsUnderTopBar { applyContentInsetBehavior() }
    // The pin line and the minimum content height follow the bars without an invalidation here:
    // UIKit moves the offset by the bars' change, and that scroll lays the pinned header out again.
    // An invalidation, even one naming only the header, lays every row out again. Mid-rotation,
    // while the side inset sits on one side only, that is at a narrower width, from estimates for
    // the rows off screen: the list loses the reader's place and builds rows for the passing width.
  }

  /// Keeps UIKit's automatic insets and cancels only the top one, so the header
  /// starts under the bar. `.never` is not an option: it hands each cell the safe
  /// area it overlaps, UIHostingConfiguration adds that to the cell's height, and
  /// a row straddling the tab bar then grows on every pass (layout feedback loop).
  private func applyContentInsetBehavior() {
    guard let collectionView else { return }
    collectionView.contentInsetAdjustmentBehavior = .automatic
    let top = extendsUnderTopBar ? -view.safeAreaInsets.top : 0
    if collectionView.contentInset.top != top {
      collectionView.contentInset = UIEdgeInsets(top: top, left: 0, bottom: 0, right: 0)
    }
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    cancelPrefetching()
  }

  func cancelTasks() {
    refreshTask?.cancel()
    refreshTask = nil
    loadMoreTask?.cancel()
    loadMoreTask = nil
    collectionView?.refreshControl?.endRefreshing()
    cancelPrefetching()
  }

  func stopThemeObserver() {
    themeObserver?.stopObserving()
    themeObserver = nil
      shellEnvObserver?.stopObserving()
      shellEnvObserver = nil
  }

  private func bindThemeObserver() {
    themeObserver?.stopObserving()
    themeObserver = nil
    guard let themeManager = appState?.themeManager else { return }
    themeObserver = UIKitStateObserver(observing: themeManager) { [weak self] _ in
      self?.handleLiveAppearanceChange()
    }
  }

    private func bindShellEnvironmentObserver() {
      shellEnvObserver?.stopObserving()
      shellEnvObserver = nil
      guard let shellEnvironment else { return }
      shellEnvObserver = UIKitStateObserver(
        observing: shellEnvironment,
        tracking: { env in
          _ = (
            env.catbirdTheme,
            env.fontManager,
            env.displayScale,
            env.colorScheme,
            env.colorSchemeContrast,
            env.legibilityWeight,
            env.dynamicTypeSize,
            env.accessibilityReduceMotion,
            env.accessibilityReduceTransparency,
            env.scenePhase,
            env.platformAgePresenter,
            env.composerTransitionNamespace,
            env.composeOverlayActions,
            env.modelContext
          )
        },
        onChange: { [weak self] env in
          self?.applyShellEnvironment(env)
        }
      )
    }

    func applyShellEnvironment(_ env: CatbirdShellEnvironment) {
      var updated = hostingEnvironment
      updated.catbirdTheme = env.catbirdTheme
      updated.fontManager = env.fontManager
      updated.displayScale = env.displayScale
      updated.colorScheme = env.colorScheme
      updated.legibilityWeight = env.legibilityWeight
      updated.dynamicTypeSize = env.dynamicTypeSize
      updated.scenePhase = env.scenePhase
      updated.platformAgePresenter = env.platformAgePresenter
      updated.composerTransitionNamespace = env.composerTransitionNamespace
      updated.mainComposeOverlayActions = env.composeOverlayActions
      if let modelContext = env.modelContext {
        updated.modelContext = modelContext
      }
      hostingEnvironment = updated
      if isViewLoaded, dataSource != nil, needsRowReconfiguration {
        applySnapshot()
      }
    }

  private func handleLiveAppearanceChange() {
    syncSlotEnvironments()
    guard isViewLoaded, dataSource != nil else { return }
    needsRowReconfiguration = true
    applySnapshot()
  }

  private var currentSlotPresence: SlotPresence {
    SlotPresence(
      hasHeader: headerSlot.hasContent,
      hasPinnedHeader: pinnedHeaderSlot.hasContent,
      hasEmpty: emptySlot.hasContent,
      hasFooter: footerSlot.hasContent
    )
  }

  private func syncSlotEnvironments() {
    let resolved = resolvedHostingEnvironment()
      hasSyncedSlotEnvironments = true
    headerSlot.environment = resolved
    pinnedHeaderSlot.environment = resolved
    emptySlot.environment = resolved
    footerSlot.environment = resolved
  }

  private func syncSlotAppState() {
    headerSlot.appState = appState
    pinnedHeaderSlot.appState = appState
    emptySlot.appState = appState
    footerSlot.appState = appState
      headerSlot.sceneContext = sceneContext
      pinnedHeaderSlot.sceneContext = sceneContext
      emptySlot.sceneContext = sceneContext
      footerSlot.sceneContext = sceneContext
      headerSlot.appStateManager = appStateManager
      pinnedHeaderSlot.appStateManager = appStateManager
      emptySlot.appStateManager = appStateManager
      footerSlot.appStateManager = appStateManager
  }

  private func cancelPrefetching() {
    for task in prefetchTasks.values { task.cancel() }
    prefetchTasks.removeAll()
  }

  /// - Parameter scope: what the key belongs to, such as one account's view of one profile.
  ///   Keys of one scope are tabs of one screen; a pinned header keeps its place across them.
    func updateScrollPosition(
      key: String?,
      scope: String? = nil,
      requestID: Int,
      pinnedHeaderRequestID: Int = 0
    ) {
    if key != scrollPositionKey {
      let currentOffset = collectionView.map { max(0, $0.contentOffset.y + $0.adjustedContentInset.top) }
      if let oldKey = scrollPositionKey, let currentOffset {
        savedOffsets[oldKey] = currentOffset
      }
      cancelTasks()
      scrollPositionKey = key
      needsRowReconfiguration = true
      pendingScrollOffset = PostListPinnedScrollRestoration.offset(
        saved: key.flatMap { savedOffsets[$0] },
        current: currentOffset ?? 0,
        pinOffset: pinnedLayout?.pinOffset,
        isSameScope: scope == scrollPositionScope
      )
      scrollPositionScope = scope
      animatePendingScroll = false
    }
    if requestID != scrollToTopRequestID {
      scrollToTopRequestID = requestID
      pendingScrollOffset = 0
      animatePendingScroll = true
    }
      if pinnedHeaderRequestID != scrollToPinnedHeaderRequestID {
        scrollToPinnedHeaderRequestID = pinnedHeaderRequestID
        if let pinOffset = pinnedLayout?.pinOffset {
          pendingScrollOffset = pinOffset
          animatePendingScroll = !UIAccessibility.isReduceMotionEnabled
        }
      }
  }

    func apply(
      entries: [PostListEntry],
      headerView: AnyView? = nil,
      pinnedHeaderView: AnyView? = nil,
      emptyView: AnyView? = nil,
      footerView: AnyView? = nil,
      hasMore: Bool = false,
      isLoadingMore: Bool = false,
      footerState: PostListFooterState = .hidden,
      animated: Bool = false
    ) {
      self.headerView = headerView
      self.pinnedHeaderView = pinnedHeaderView
      self.emptyView = emptyView
      self.footerView = footerView
      setEntries(
        entries,
        hasMore: hasMore,
        isLoadingMore: isLoadingMore,
        footerState: footerState,
        animated: animated
      )
    }

  func setEntries(
    _ newEntries: [PostListEntry],
    hasMore: Bool,
    isLoadingMore: Bool,
    footerState: PostListFooterState,
    animated: Bool = false
  ) {
    self.hasMore = hasMore
    self.isLoadingMore = isLoadingMore
    let slotPresence = currentSlotPresence
    if hasAppliedInitialSnapshot,
       footerState == self.footerState,
       slotPresence == appliedSlotPresence,
       !needsRowReconfiguration,
       pendingScrollOffset == nil,
       !deferredSnapshot.pending,
       deduplicatedEntriesMatchCurrent(newEntries) {
      return
    }
    self.footerState = footerState
    entries.removeAll(keepingCapacity: true)
    entriesByID.removeAll(keepingCapacity: true)
    entryIndicesByID.removeAll(keepingCapacity: true)
    for entry in newEntries {
      let id = entry.id
      guard entriesByID[id] == nil else { continue }
      entryIndicesByID[id] = entries.count
      entriesByID[id] = entry
      entries.append(entry)
    }
    for id in Array(prefetchTasks.keys) where entriesByID[id] == nil {
      prefetchTasks.removeValue(forKey: id)?.cancel()
    }
    if isViewLoaded { applySnapshot(animated: animated) }
  }

  private func deduplicatedEntriesMatchCurrent(_ newEntries: [PostListEntry]) -> Bool {
    if newEntries.count < entries.count { return false }
    if newEntries.count == entries.count {
      for index in entries.indices where newEntries[index].id != entries[index].id || newEntries[index] != entries[index] {
        return false
      }
      return true
    }
    var seen = Set<String>(minimumCapacity: entries.count)
    var currentIndex = 0
    for entry in newEntries {
      let id = entry.id
      guard seen.insert(id).inserted else { continue }
      guard currentIndex < entries.count,
            entries[currentIndex].id == id,
            entries[currentIndex] == entry
      else {
        return false
      }
      currentIndex += 1
    }
    return currentIndex == entries.count
  }

  func scrollToTop(animated: Bool = true) {
    guard let collectionView else { return }
    collectionView.setContentOffset(CGPoint(x: 0, y: -collectionView.adjustedContentInset.top), animated: animated)
  }

    func scrollToPinnedHeader(animated: Bool = true) {
      guard let collectionView, let pinOffset = pinnedLayout?.pinOffset else { return }
      let topInset = collectionView.adjustedContentInset.top
      let visibleHeight = collectionView.bounds.height - collectionView.adjustedContentInset.bottom
      let maxOffset = max(-topInset, collectionView.contentSize.height - visibleHeight)
      let targetY = min(pinOffset - topInset, maxOffset)
      collectionView.setContentOffset(CGPoint(x: 0, y: targetY), animated: animated)
    }

  private func setupCollectionView() {
    let layout = PostListPinnedHeaderLayout { [weak self] sectionIndex, environment in
      self?.layoutSection(at: sectionIndex, environment: environment)
    }
    let collectionView = LayoutReportingCollectionView(frame: .zero, collectionViewLayout: layout)
    collectionView.didLayoutSubviews = { [weak self] in self?.pinnedHeaderDidLayout() }
    self.collectionView = collectionView
    collectionView.translatesAutoresizingMaskIntoConstraints = false
    collectionView.backgroundColor = .clear
    collectionView.delegate = self
    collectionView.prefetchDataSource = self
    collectionView.directionalLayoutMargins = .zero
    collectionView.alwaysBounceVertical = true
    collectionView.keyboardDismissMode = .onDrag
    collectionView.scrollsToTop = isScrollsToTop
    applyContentInsetBehavior()
    view.addSubview(collectionView)
    NSLayoutConstraint.activate([
      collectionView.topAnchor.constraint(equalTo: view.topAnchor),
      collectionView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      collectionView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    applyRefreshStyle()
    collectionView.registerForTraitChanges([
      UITraitUserInterfaceStyle.self,
      UITraitAccessibilityContrast.self,
      UITraitPreferredContentSizeCategory.self,
      UITraitLegibilityWeight.self
    ]) { [weak self] (_: UICollectionView, _: UITraitCollection) in
      self?.handleLiveAppearanceChange()
    }
  }

  private func applyRefreshStyle() {
    guard let collectionView else { return }
    if refreshesFromHeaderPull {
      collectionView.refreshControl = nil
      collectionView.accessibilityCustomActions = [
        UIAccessibilityCustomAction(
          name: String(localized: "Refresh", comment: "Accessibility action that reloads the current screen.")
        ) { [weak self] _ in
          self?.handleRefresh()
          return true
        },
      ]
      return
    }
    collectionView.accessibilityCustomActions = nil
    #if !targetEnvironment(macCatalyst)
    let refresh = UIRefreshControl()
    refresh.addTarget(self, action: #selector(handleRefresh), for: .valueChanged)
    collectionView.refreshControl = refresh
    #endif
  }

  func scrollViewWillEndDragging(
    _ scrollView: UIScrollView,
    withVelocity velocity: CGPoint,
    targetContentOffset: UnsafeMutablePointer<CGPoint>
  ) {
    guard refreshesFromHeaderPull,
          -(scrollView.contentOffset.y + scrollView.adjustedContentInset.top)
            >= FlexibleHeaderGeometry.refreshPullDistance
    else { return }
    handleRefresh()
  }

  @objc private func handleRefresh() {
    guard let onRefresh, refreshTask == nil else {
      collectionView.refreshControl?.endRefreshing()
      return
    }
    let pendingPage = loadMoreTask
    pendingPage?.cancel()
    loadMoreTask = nil
    refreshTask = Task { @MainActor [weak self] in
      await pendingPage?.value
      guard !Task.isCancelled else { return }
      await onRefresh()
      guard !Task.isCancelled, let self else { return }
      self.refreshTask = nil
      self.collectionView.refreshControl?.endRefreshing()
    }
  }

  private final class PostListRowCell: UICollectionViewListCell {
    override init(frame: CGRect) {
      super.init(frame: frame)
      CollectionViewCellResizeAnchor.disableImplicitLayerAnimations(on: self)
    }

    required init?(coder: NSCoder) {
      super.init(coder: coder)
      CollectionViewCellResizeAnchor.disableImplicitLayerAnimations(on: self)
    }

    override func invalidateIntrinsicContentSize() {
      UIView.performWithoutAnimation {
        super.invalidateIntrinsicContentSize()
      }
    }
  }

  private func resolvedHostingEnvironment() -> EnvironmentValues {
    var resolved = hostingEnvironment
    let traits = isViewLoaded ? collectionView.traitCollection : traitCollection
    let hasLiveUIKitTraits = viewIfLoaded?.window != nil
      || traitOverrides.contains(UITraitUserInterfaceStyle.self)
      || (isViewLoaded && collectionView.traitOverrides.contains(UITraitUserInterfaceStyle.self))
    if hasLiveUIKitTraits, traits.userInterfaceStyle != .unspecified {
      let liveScheme: ColorScheme = traits.userInterfaceStyle == .dark ? .dark : .light
      resolved.colorScheme = appState?.themeManager.effectiveColorScheme(for: liveScheme) ?? liveScheme
    } else if let override = appState?.themeManager.colorSchemeOverride {
      resolved.colorScheme = override
    }
    let effectiveContrast: ColorSchemeContrast
    if hasLiveUIKitTraits, traits.accessibilityContrast != .unspecified {
      effectiveContrast = traits.accessibilityContrast == .high ? .increased : .standard
    } else {
      effectiveContrast = resolved.colorSchemeContrast
    }
    if hasLiveUIKitTraits, traits.legibilityWeight != .unspecified {
      resolved.legibilityWeight = traits.legibilityWeight == .bold ? .bold : .regular
    }
    if let appState {
      resolved.catbirdTheme = appState.themeManager.resolvedTheme(
        for: resolved.colorScheme,
        contrast: effectiveContrast
      )
    }
    return resolved
  }

  private func hosted(_ content: AnyView, invalidateHeight: (() -> Void)? = nil) -> AnyView {
    // UIKit hosting roots do not inherit the representable's SwiftUI environment.
    // Copy scene/custom values synchronized with live UIKit traits, then apply live
    // policy/theme/font injection so cells never stay pinned to a stale Light/Dark snapshot.
      // Keep invalidateFeedRowHeight, sceneContext, and appStateManager inside
      // .environment(\.self, effectiveEnvironment) so the base environment copy does
      // not overwrite the per-cell callback or direct UIKit-hosted environments.
    let effectiveEnvironment = resolvedHostingEnvironment()
      let sizedContent =
        content
        .environment(\.invalidateFeedRowHeight, invalidateHeight)
        .modifier(
          PostListOptionalShellEnvironmentModifier(
            sceneContext: sceneContext,
            appStateManager: appStateManager
          )
        )
    if let appState {
      return AnyView(sizedContent
        .trackingModerationPolicy(of: appState)
        .applyAppStateEnvironment(appState)
        .environment(\.fontManager, appState.fontManager)
        .environment(\.self, effectiveEnvironment))
    }
    return AnyView(sizedContent.environment(\.self, effectiveEnvironment))
  }

  private func setupDataSource() {
    let headerRegistration = UICollectionView.SupplementaryRegistration<PostListPinnedHeaderView>(
      elementKind: UICollectionView.elementKindSectionHeader
    ) { [weak self] view, _, _ in
      self?.configurePinnedHeader(view)
    }
    let registration = UICollectionView.CellRegistration<PostListRowCell, Item> { [weak self] cell, _, item in
      self?.configureCell(cell, for: item)
    }
    dataSource = UICollectionViewDiffableDataSource<Section, Item>(collectionView: collectionView) {
      collectionView, indexPath, item in
      collectionView.dequeueConfiguredReusableCell(using: registration, for: indexPath, item: item)
    }
    // Only the section under a pinned header has a supplementary view: its header. Another
    // kind needs a registration of its own.
    dataSource.supplementaryViewProvider = { collectionView, kind, indexPath in
      guard kind == UICollectionView.elementKindSectionHeader else {
        assertionFailure("No supplementary view registered for \(kind)")
        return nil
      }
      return collectionView.dequeueConfiguredReusableSupplementary(using: headerRegistration, for: indexPath)
    }
  }

  private func configureCell(_ cell: PostListRowCell, for item: Item) {
    cell.backgroundConfiguration = .clear()
    cell.selectedBackgroundView = nil
    cell.directionalLayoutMargins = .zero
    let invalidateHeight: () -> Void = { [weak self, weak cell] in
      guard let self else { return }
      CollectionViewCellResizeAnchor.performTopAnchoredResize(
        in: self.collectionView,
        for: cell
      )
      self.updatePinnedHeaderState()
    }
    let content: AnyView
    switch item {
    case .header:
      let slot = headerSlot
      cell.contentConfiguration = UIHostingConfiguration {
        PostListSlotHostView(slot: slot, invalidateHeight: invalidateHeight)
          .id(item)
      }
      .margins(.all, 0)
      return
    case .row(let id):
      guard let entry = entriesByID[id], let rowViewBuilder else {
        cell.contentConfiguration = nil
        return
      }
      content = rowViewBuilder(entry)
    case .empty:
      let slot = emptySlot
      cell.contentConfiguration = UIHostingConfiguration {
        PostListSlotHostView(slot: slot, invalidateHeight: invalidateHeight)
          .id(item)
      }
      .margins(.all, 0)
      return
    case .footer:
      if footerSlot.hasContent {
        let slot = footerSlot
        cell.contentConfiguration = UIHostingConfiguration {
          PostListSlotHostView(slot: slot, invalidateHeight: invalidateHeight)
            .id(item)
        }
        .margins(.all, 0)
        return
      }
      content = AnyView(PostListPaginationFooterView(state: footerState) { [weak self] in
        self?.triggerLoadMoreTask()
      })
    }
    let root = hosted(content, invalidateHeight: invalidateHeight)
    let accountID = appState?.userDID
    cell.contentConfiguration = UIHostingConfiguration {
      // Per-item identity: a reused cell must not carry the previous row's SwiftUI state.
      root.id(accountID).id(item)
    }
    .margins(.all, 0)
  }

  private func applySnapshot(animated: Bool = false) {
    guard let dataSource else { return }
    // Applying a snapshot lays the list out again, and UIKit then clamps an offset past the
    // top back into bounds at once: a pull, or its bounce back, snaps shut. A refresh started
    // by the pull changes state while the banner is still springing back, so wait until the
    // list is back inside its bounds. A requested scroll moves the list anyway, so it goes ahead.
    if pendingScrollOffset == nil, isPulledPastTop {
      deferredSnapshot = (deferredSnapshot.animated || animated, true)
      return
    }
    let animated = animated || deferredSnapshot.animated
    deferredSnapshot = (false, false)
    let previous = dataSource.snapshot()
    var snapshot = makeSnapshot()
    preparePinnedHeader(for: snapshot)

    var changed: [Item] = []
    for entry in entries {
      let item = Item.row(entry.id)
      if previous.indexOfItem(item) != nil,
         needsRowReconfiguration || previousEntriesByID[entry.id].map({ $0 != entry }) == true {
        changed.append(item)
      }
    }
    let footerKindChanged = appliedSlotPresence.hasFooter != currentSlotPresence.hasFooter
    if (needsRowReconfiguration || previousFooterState != footerState || footerKindChanged),
       previous.indexOfItem(.footer) != nil, snapshot.indexOfItem(.footer) != nil {
      changed.append(.footer)
    }
    snapshot.reconfigureItems(changed)
    previousEntriesByID = entriesByID
    previousFooterState = footerState
    appliedSlotPresence = currentSlotPresence
    hasAppliedInitialSnapshot = true
    needsRowReconfiguration = false
    snapshotRevision &+= 1
    let revision = snapshotRevision
    dataSource.apply(snapshot, animatingDifferences: animated) { [weak self] in
      guard let self, self.snapshotRevision == revision else { return }
      if let offset = self.pendingScrollOffset {
        self.collectionView.layoutIfNeeded()
        let inset = self.collectionView.adjustedContentInset
        let maximum = max(-inset.top, self.collectionView.contentSize.height - self.collectionView.bounds.height + inset.bottom)
        let target = min(maximum, max(-inset.top, offset - inset.top))
        self.pendingScrollOffset = nil
        self.collectionView.setContentOffset(CGPoint(x: 0, y: target), animated: self.animatePendingScroll)
        self.reportScrollOffset(target + inset.top)
      }
      self.updatePinnedHeaderState()
      self.triggerLoadMoreForVisibleRows()
    }
  }

  func collectionView(_ collectionView: UICollectionView, willDisplay cell: UICollectionViewCell, forItemAt indexPath: IndexPath) {
    triggerLoadMoreIfNeeded(at: indexPath)
  }

  func scrollViewDidScroll(_ scrollView: UIScrollView) {
    guard !CollectionViewCellResizeAnchor.isPerformingResize else { return }
    updatePinnedHeaderState()
    VideoCoordinator.shared.viewportDidScroll()
    guard pendingScrollOffset == nil else { return }
    reportScrollOffset(scrollView.contentOffset.y + scrollView.adjustedContentInset.top)
    if deferredSnapshot.pending, !isPulledPastTop { applySnapshot() }
  }

  /// The list is pulled, or still springing back, past its top.
  private var isPulledPastTop: Bool {
    guard let collectionView else { return false }
    return collectionView.contentOffset.y < -collectionView.adjustedContentInset.top - 0.5
  }

  private func triggerLoadMoreIfNeeded(at indexPath: IndexPath) {
    guard footerState != .failed, let item = dataSource.itemIdentifier(for: indexPath) else { return }
    switch item {
    case .footer:
      if footerView == nil {
        triggerLoadMoreTask()
      }
    case .row(let id):
      if let index = entryIndicesByID[id], index >= max(0, entries.count - loadMorePrefetchThreshold) {
        triggerLoadMoreTask()
      }
    case .header, .empty:
      break
    }
  }

  private func triggerLoadMoreForVisibleRows() {
    guard isViewLoaded else { return }
    for indexPath in collectionView.indexPathsForVisibleItems {
      triggerLoadMoreIfNeeded(at: indexPath)
    }
  }

  private func triggerLoadMoreTask() {
    guard hasMore, !isLoadingMore, loadMoreTask == nil, refreshTask == nil, let onLoadMore else { return }
    loadMoreTask = Task { @MainActor [weak self] in
      await onLoadMore()
      await Task.yield()
      guard !Task.isCancelled, let self else { return }
      self.loadMoreTask = nil
      self.triggerLoadMoreForVisibleRows()
    }
  }

  func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
    guard let appState, let client = appState.atProtoClient else { return }
    let policy = appState.moderationPolicy
    let displayScale = max(collectionView.traitCollection.displayScale, 1)
    for indexPath in indexPaths {
      // Match the small look-ahead window instead of retaining work for a whole fling.
      guard prefetchTasks.count < 6 else { break }
      guard case .row(let id)? = dataSource.itemIdentifier(for: indexPath),
            let entry = entriesByID[id], prefetchTasks[id] == nil else { continue }
      prefetchTasks[id] = Task(priority: .utility) { @MainActor [weak self] in
        guard !Task.isCancelled else { return }
        switch entry {
        case .post(let box):
          await FeedPrefetchingManager.shared.prefetchPostData(
            post: box.value, client: client, policy: policy, displayScale: displayScale)
          await Self.prewarmVideo(for: box.value, appState: appState)
        case .feedPost(let box):
          await FeedPrefetchingManager.shared.prefetchPostData(
            postBox: box, client: client, policy: policy, displayScale: displayScale)
          await Self.prewarmVideo(for: box.value.post, appState: appState)
        case .bookmark(let box):
          if case .appBskyFeedDefsPostView(let post) = box.value.item {
            await FeedPrefetchingManager.shared.prefetchPostData(
              post: post, client: client, policy: policy, displayScale: displayScale)
            await Self.prewarmVideo(for: post, appState: appState)
          }
        }
        guard !Task.isCancelled else { return }
        self?.prefetchTasks[id] = nil
      }
    }
  }

  func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
    for indexPath in indexPaths {
      guard case .row(let id)? = dataSource.itemIdentifier(for: indexPath) else { continue }
      prefetchTasks.removeValue(forKey: id)?.cancel()
    }
  }

  private static func prewarmVideo(for post: AppBskyFeedDefs.PostView, appState: AppState) async {
    guard !Task.isCancelled, appState.appSettings.autoplayVideos,
          case .appBskyEmbedVideoView(let video)? = post.embed,
          let url = video.playlist.url else { return }
    let media = appState.moderationPolicy.decide(post: post).ui(.contentMedia)
    guard !media.filter, !media.blur else { return }
    let model = VideoModel(
      id: url.absoluteString, url: url,
      type: .hlsStream(playlistURL: url, cid: video.cid, aspectRatio: nil),
      aspectRatio: 16.0 / 9.0
    )
    await VideoAssetManager.shared.prewarm(model)
  }
}

// MARK: - Scroll reports

extension PostListCollectionController {
  /// Runs SwiftUI's changes to this controller, holding back scroll reports they cause.
  func applySwiftUIUpdate(_ update: () -> Void) {
    isApplyingSwiftUIUpdate = true
    update()
    isApplyingSwiftUIUpdate = false
    // A layout pass during the update may have used up the one a held-back report asked for.
    if needsScrollReport { viewIfLoaded?.setNeedsLayout() }
  }

  private func reportScrollOffset(_ offset: CGFloat) {
    guard isApplyingSwiftUIUpdate else {
      onScrollOffsetChanged?(offset)
      return
    }
    needsScrollReport = true
    viewIfLoaded?.setNeedsLayout()
  }
}

// MARK: - Layout and pinned header

extension PostListCollectionController {
  private var pinnedLayout: PostListPinnedHeaderLayout? {
    collectionView?.collectionViewLayout as? PostListPinnedHeaderLayout
  }

  /// One section, or with a pinned header two: the header item above it, everything else under it.
  private func makeSnapshot() -> NSDiffableDataSourceSnapshot<Section, Item> {
    var snapshot = NSDiffableDataSourceSnapshot<Section, Item>()
    snapshot.appendSections([.main])
    if headerView != nil { snapshot.appendItems([.header]) }
    if pinnedHeaderView != nil { snapshot.appendSections([.content]) }
    snapshot.appendItems(entries.map { .row($0.id) })
    if entries.isEmpty, emptyView != nil { snapshot.appendItems([.empty]) }
    if footerView != nil || (footerState != .hidden && footerState != .end) { snapshot.appendItems([.footer]) }
    return snapshot
  }

  /// Points the layout at the snapshot's pinned section and sets the matching edge style.
  private func preparePinnedHeader(for snapshot: NSDiffableDataSourceSnapshot<Section, Item>) {
    pinnedLayout?.pinnedSection = snapshot.indexOfSection(.content)
    applyPinnedHeaderEdgeStyle()
  }

  /// The plain, separator-free list every section uses. Only the section under a pinned
  /// header has a (supplementary) header; rows keep the bookmark swipe action either way.
  func listConfiguration(hasPinnedHeader: Bool) -> UICollectionLayoutListConfiguration {
    var configuration = UICollectionLayoutListConfiguration(appearance: .plain)
    configuration.backgroundColor = .clear
    configuration.showsSeparators = false
    if hasPinnedHeader {
      configuration.headerMode = .supplementary
      configuration.headerTopPadding = 0
    }
    configuration.trailingSwipeActionsConfigurationProvider = { [weak self] indexPath in
      self?.trailingSwipeActions(for: indexPath)
    }
    return configuration
  }

  func trailingSwipeActions(for indexPath: IndexPath) -> UISwipeActionsConfiguration? {
    guard let onRemoveBookmark,
          case .row(let id)? = dataSource.itemIdentifier(for: indexPath),
          case .bookmark(let box)? = entriesByID[id] else { return nil }
    let action = UIContextualAction(
      style: .destructive,
      title: String(localized: "Remove Bookmark", comment: "Swipe action button to remove a saved bookmark")
    ) { _, _, completion in
      Task { @MainActor in
        completion(await onRemoveBookmark(box.value))
      }
    }
    action.image = UIImage(systemName: "bookmark.slash")
    return UISwipeActionsConfiguration(actions: [action])
  }

  private func layoutSection(at index: Int, environment: NSCollectionLayoutEnvironment) -> NSCollectionLayoutSection {
    if let layout = pinnedLayout, let pinnedSection = layout.pinnedSection, index < pinnedSection {
      return layout.sectionAbovePinnedHeader()
    }
    let hasPinnedHeader = pinnedLayout?.pinnedSection == index
    let section = NSCollectionLayoutSection.list(
      using: listConfiguration(hasPinnedHeader: hasPinnedHeader), layoutEnvironment: environment
    )
    section.boundarySupplementaryItems = section.boundarySupplementaryItems.map { item in
      if item.elementKind == UICollectionView.elementKindSectionHeader {
        item.pinToVisibleBounds = true
        // Rows scroll underneath it.
        item.zIndex = 10
      }
      return item
    }
    return section
  }

  private func configurePinnedHeader(_ view: PostListPinnedHeaderView) {
    view.backgroundConfiguration = .clear()
    view.directionalLayoutMargins = .zero
    let slot = pinnedHeaderSlot
    view.contentConfiguration = UIHostingConfiguration {
      PostListSlotHostView(slot: slot)
    }
    .margins(.all, 0)
    if let collectionView {
        view.update(
          isPinned: isHeaderPinned,
          barHeight: pinnedLayout?.pinInset ?? 0,
          scrollView: collectionView,
          themeManager: appState?.themeManager
        )
    }
  }

  /// Tracks whether the header sits at its pin line, and gives it its backing only then
  /// (`PostListPinnedHeaderView`): rows scroll behind it only while it is pinned.
  private func updatePinnedHeaderState() {
    guard let layout = pinnedLayout, let collectionView else { return }
    let pinOffset = layout.pinOffset
    // While a layout change moves the pin line or resizes the list, a scroll (an offset clamped
    // to new content) says nothing about whether the header should stay pinned; the end of the
    // pass decides.
    guard pinOffset == laidOutPinOffset, collectionView.bounds.size == laidOutSize else { return }
      defer { recordReadersPlace(in: layout) }
    let offset = collectionView.contentOffset.y + collectionView.adjustedContentInset.top
    let isPinned = pinOffset.map { offset >= $0 - PostListPinnedScrollRestoration.pinTolerance } ?? false
    // The bars' height matters for the backing before iOS 26, which reaches up behind them.
    guard isPinned != isHeaderPinned || layout.pinInset != pinnedHeaderBarHeight else { return }
    isHeaderPinned = isPinned
    pinnedHeaderBarHeight = layout.pinInset
    for case let view as PostListPinnedHeaderView in collectionView.visibleSupplementaryViews(
      ofKind: UICollectionView.elementKindSectionHeader
    ) {
        view.update(
          isPinned: isPinned,
          barHeight: layout.pinInset,
          scrollView: collectionView,
          themeManager: appState?.themeManager
        )
    }
  }

    private func recordReadersPlace(in layout: PostListPinnedHeaderLayout) {
      readersPlace = nil
      guard isHeaderPinned, let collectionView else { return }
      let pinLine = collectionView.contentOffset.y + layout.pinInset
      var place: (indexPath: IndexPath, top: CGFloat)?
      for cell in collectionView.visibleCells {
        let top = cell.frame.minY
        guard top >= pinLine, top < place?.top ?? .infinity,
          let indexPath = collectionView.indexPath(for: cell)
        else { continue }
        place = (indexPath, top)
      }
      // With one row filling the screen, there is none to go by: the place is left to UIKit.
      guard let place, let item = dataSource.itemIdentifier(for: place.indexPath) else { return }
      readersPlace = (item, place.top - pinLine)
    }

    /// Puts the reader's row back where it was under the bars after a resize. Rows above it change
    /// height with the width, and UIKit does not always move the offset by that: iOS 27.0 did on the
    /// way back to portrait, iOS 27.2 does not.
    private func restoreReadersPlace() {
      guard let readersPlace, let layout = pinnedLayout, let collectionView,
        !collectionView.isTracking, !collectionView.isDecelerating,
        let indexPath = dataSource.indexPath(for: readersPlace.item),
        let top = layout.layoutAttributesForItem(at: indexPath)?.frame.minY
      else { return }
      let visibleHeight = collectionView.bounds.height - collectionView.adjustedContentInset.bottom
      let maximum = layout.collectionViewContentSize.height - visibleHeight
      let target = min(top - layout.pinInset - readersPlace.distance, maximum)
      guard abs(target - collectionView.contentOffset.y) >= 0.5 else { return }
      collectionView.setContentOffset(CGPoint(x: 0, y: target), animated: false)
    }

  /// Runs after each layout pass. A pass that moved the pin offset changed the height of the
  /// content above the header: more profile information, larger text, or rewrapping after a
  /// rotation. A pass that resized the list (a rotation, a resized iPad window) can leave a
  /// short tab too short for its offset, which UIKit clamps. Either way, a header that was
  /// pinned goes back to its pin line. Scrolling moves neither, so this never works against
  /// someone scrolling, VoiceOver or scroll-to-top.
  private func pinnedHeaderDidLayout() {
    guard let collectionView else { return }
    let pinOffset = pinnedLayout?.pinOffset
    let size = collectionView.bounds.size
    guard pinOffset != laidOutPinOffset || size != laidOutSize else { return }
      let isResized = size != laidOutSize
    laidOutPinOffset = pinOffset
    laidOutSize = size
    if isHeaderPinned, pendingScrollOffset == nil, let pinOffset {
        if isResized { restoreReadersPlace() }
      let inset = collectionView.adjustedContentInset.top
      if collectionView.contentOffset.y + inset < pinOffset - PostListPinnedScrollRestoration.pinTolerance {
        collectionView.setContentOffset(CGPoint(x: 0, y: pinOffset - inset), animated: false)
      }
    }
    updatePinnedHeaderState()
  }

  /// A list with a pinned header uses the soft top edge, so the blur behind the header fades
  /// out instead of ending in a line; other lists keep the automatic style. Not the hard edge
  /// while pinned: it would stay opaque down to the header, but it also takes the touches meant
  /// for a header inside the scroll view, so the picker could not be used while pinned. The soft
  /// edge fades out across the header, so the header backs its own translucent controls.
  private func applyPinnedHeaderEdgeStyle() {
    #if compiler(>=6.2)
    if #available(iOS 26.0, *), let collectionView {
      let style: UIScrollEdgeEffect.Style = pinnedLayout?.pinnedSection != nil ? .soft : .automatic
      if collectionView.topEdgeEffect.style != style { collectionView.topEdgeEffect.style = style }
    }
    #endif
  }
}

private struct PostListCollectionRepresentable: UIViewControllerRepresentable {
  let list: PostListCollectionView
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.colorSchemeContrast) private var colorSchemeContrast
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.legibilityWeight) private var legibilityWeight
    @Environment(\.scenePhase) private var scenePhase

  func makeUIViewController(context: Context) -> PostListCollectionController {
    let controller = PostListCollectionController()
    updateUIViewController(controller, context: context)
    return controller
  }

  func updateUIViewController(_ controller: PostListCollectionController, context: Context) {
    var environment = context.environment
    environment.colorScheme = colorScheme
    environment.catbirdTheme = catbirdTheme
    _ = colorSchemeContrast
    environment.dynamicTypeSize = dynamicTypeSize
    environment.legibilityWeight = legibilityWeight
      environment.scenePhase = scenePhase
    controller.applySwiftUIUpdate {
      controller.updateScrollPosition(
          key: list.scrollPositionKey,
          scope: list.scrollPositionScope,
          requestID: list.scrollToTopRequestID,
          pinnedHeaderRequestID: list.scrollToPinnedHeaderRequestID
      )
      controller.hostingEnvironment = environment
      controller.appState = list.appState
      controller.headerView = list.headerView
      controller.pinnedHeaderView = list.pinnedHeaderView
      controller.rowViewBuilder = list.rowView
      controller.emptyView = list.emptyView
      controller.footerView = list.footerView
      controller.onLoadMore = list.onLoadMore
      controller.onRefresh = list.onRefresh
      controller.onRemoveBookmark = list.onRemoveBookmark
      controller.onScrollOffsetChanged = list.onScrollOffsetChanged
      controller.isScrollsToTop = list.scrollsToTop
      controller.extendsUnderTopBar = list.extendsUnderTopBar
      controller.refreshesFromHeaderPull = list.refreshesFromHeaderPull
      controller.setEntries(list.entries, hasMore: list.hasMore, isLoadingMore: list.isLoadingMore, footerState: list.footerState)
      controller.view.accessibilityIdentifier = list.accessibilityIdentifier
    }
  }

  static func dismantleUIViewController(_ controller: PostListCollectionController, coordinator: ()) {
    // This runs during a SwiftUI update, and ending a refresh moves the offset, which would
    // report into the departing view's state.
    controller.onScrollOffsetChanged = nil
    controller.stopThemeObserver()
    controller.cancelTasks()
  }
}
#endif

/// Keep construction shared across platforms; macOS retains native List behavior.
struct PostListCollectionView: View {
  var entries: [PostListEntry]
  var headerView: AnyView?
  /// Sits under `headerView` and pins below the navigation bar once scrolled up to it (iOS).
  var pinnedHeaderView: AnyView?
  var rowView: (PostListEntry) -> AnyView
  var emptyView: AnyView?
  var footerView: AnyView?
  var hasMore: Bool
  var isLoadingMore: Bool
  var footerState: PostListFooterState
  var onLoadMore: (@MainActor () async -> Void)?
  var onRefresh: (@MainActor () async -> Void)?
  var onRemoveBookmark: (@MainActor (AppBskyBookmarkDefs.BookmarkView) async -> Bool)?
  var onScrollOffsetChanged: ((CGFloat) -> Void)?
  var scrollsToTop: Bool
  var scrollPositionKey: String?
  /// What `scrollPositionKey` belongs to, such as one account's view of one profile: keys of one
  /// scope are tabs of one screen, and a pinned header keeps its place across them.
  var scrollPositionScope: String?
  var scrollToTopRequestID: Int
  var scrollToPinnedHeaderRequestID: Int = 0
  var appState: AppState?
  var accessibilityIdentifier: String?
  var extendsUnderTopBar = false

  /// Draws the first row under a transparent navigation bar (profile banners).
  /// Pair with `.ignoresSafeArea(edges: .top)`.
  func extendingUnderTopBar() -> Self {
    var copy = self
    copy.extendsUnderTopBar = true
    return copy
  }

  var refreshesFromHeaderPull = false

  /// Refreshes from a pull on the first row's stretchy banner instead of a
  /// `UIRefreshControl`. Pair with a header that uses `.flexibleHeaderContent()`,
  /// which draws the refresh indicator, and report `onRefresh`'s progress to its
  /// `FlexibleHeaderGeometry` with `refresh(_:)`.
  func refreshingFromHeaderPull() -> Self {
    var copy = self
    copy.refreshesFromHeaderPull = true
    return copy
  }

  init(
    entries: [PostListEntry],
    headerView: AnyView? = nil,
    pinnedHeaderView: AnyView? = nil,
    rowView: @escaping (PostListEntry) -> AnyView,
    emptyView: AnyView? = nil,
    footerView: AnyView? = nil,
    hasMore: Bool = false,
    isLoadingMore: Bool = false,
    footerState: PostListFooterState = .hidden,
    onLoadMore: (@MainActor () async -> Void)? = nil,
    onRefresh: (@MainActor () async -> Void)? = nil,
    onRemoveBookmark: (@MainActor (AppBskyBookmarkDefs.BookmarkView) async -> Bool)? = nil,
    onScrollOffsetChanged: ((CGFloat) -> Void)? = nil,
    scrollsToTop: Bool = true,
    scrollPositionKey: String? = nil,
    scrollPositionScope: String? = nil,
    scrollToTopRequestID: Int = 0,
    scrollToPinnedHeaderRequestID: Int = 0,
    appState: AppState? = nil,
    accessibilityIdentifier: String? = nil
  ) {
    self.entries = entries
    self.headerView = headerView
    self.pinnedHeaderView = pinnedHeaderView
    self.rowView = rowView
    self.emptyView = emptyView
    self.footerView = footerView
    self.hasMore = hasMore
    self.isLoadingMore = isLoadingMore
    self.footerState = footerState
    self.onLoadMore = onLoadMore
    self.onRefresh = onRefresh
    self.onRemoveBookmark = onRemoveBookmark
    self.onScrollOffsetChanged = onScrollOffsetChanged
    self.scrollsToTop = scrollsToTop
    self.scrollPositionKey = scrollPositionKey
    self.scrollPositionScope = scrollPositionScope
    self.scrollToTopRequestID = scrollToTopRequestID
    self.scrollToPinnedHeaderRequestID = scrollToPinnedHeaderRequestID
    self.appState = appState
    self.accessibilityIdentifier = accessibilityIdentifier
  }

  init(
    posts: [AppBskyFeedDefs.PostView],
    headerView: AnyView? = nil,
    emptyView: AnyView? = nil,
    hasMore: Bool = false,
    isLoadingMore: Bool = false,
    footerState: PostListFooterState = .hidden,
    onLoadMore: (@MainActor () async -> Void)? = nil,
    onRefresh: (@MainActor () async -> Void)? = nil,
    onScrollOffsetChanged: ((CGFloat) -> Void)? = nil,
    scrollsToTop: Bool = true,
    scrollPositionKey: String? = nil,
    scrollToTopRequestID: Int = 0,
    appState: AppState? = nil,
    accessibilityIdentifier: String? = nil,
    @ViewBuilder rowView: @escaping (AppBskyFeedDefs.PostView) -> some View
  ) {
    self.init(
      entries: posts.map { .post(EquatableBox($0)) },
      headerView: headerView,
      rowView: { entry in
        if case .post(let box) = entry { return AnyView(rowView(box.value)) }
        return AnyView(EmptyView())
      },
      emptyView: emptyView, hasMore: hasMore, isLoadingMore: isLoadingMore,
      footerState: footerState, onLoadMore: onLoadMore, onRefresh: onRefresh,
      onScrollOffsetChanged: onScrollOffsetChanged, scrollsToTop: scrollsToTop,
      scrollPositionKey: scrollPositionKey, scrollToTopRequestID: scrollToTopRequestID,
      appState: appState, accessibilityIdentifier: accessibilityIdentifier
    )
  }

  init(
    boxedPosts: [EquatableBox<AppBskyFeedDefs.FeedViewPost>],
    headerView: AnyView? = nil,
    pinnedHeaderView: AnyView? = nil,
    emptyView: AnyView? = nil,
    hasMore: Bool = false,
    isLoadingMore: Bool = false,
    footerState: PostListFooterState = .hidden,
    onLoadMore: (@MainActor () async -> Void)? = nil,
    onRefresh: (@MainActor () async -> Void)? = nil,
    onScrollOffsetChanged: ((CGFloat) -> Void)? = nil,
    scrollsToTop: Bool = true,
    scrollPositionKey: String? = nil,
    scrollPositionScope: String? = nil,
    scrollToTopRequestID: Int = 0,
    scrollToPinnedHeaderRequestID: Int = 0,
    appState: AppState? = nil,
    accessibilityIdentifier: String? = nil,
    @ViewBuilder rowView: @escaping (EquatableBox<AppBskyFeedDefs.FeedViewPost>) -> some View
  ) {
    self.init(
      entries: boxedPosts.map { .feedPost($0) },
      headerView: headerView,
      pinnedHeaderView: pinnedHeaderView,
      rowView: { entry in
        if case .feedPost(let box) = entry { return AnyView(rowView(box)) }
        return AnyView(EmptyView())
      },
      emptyView: emptyView, hasMore: hasMore, isLoadingMore: isLoadingMore,
      footerState: footerState, onLoadMore: onLoadMore, onRefresh: onRefresh,
      onScrollOffsetChanged: onScrollOffsetChanged, scrollsToTop: scrollsToTop,
      scrollPositionKey: scrollPositionKey, scrollPositionScope: scrollPositionScope,
      scrollToTopRequestID: scrollToTopRequestID,
      scrollToPinnedHeaderRequestID: scrollToPinnedHeaderRequestID,
      appState: appState, accessibilityIdentifier: accessibilityIdentifier
    )
  }

  init(
    bookmarks: [AppBskyBookmarkDefs.BookmarkView],
    headerView: AnyView? = nil,
    pinnedHeaderView: AnyView? = nil,
    emptyView: AnyView? = nil,
    footerView: AnyView? = nil,
    hasMore: Bool = false,
    isLoadingMore: Bool = false,
    footerState: PostListFooterState = .hidden,
    onLoadMore: (@MainActor () async -> Void)? = nil,
    onRefresh: (@MainActor () async -> Void)? = nil,
    onRemoveBookmark: (@MainActor (AppBskyBookmarkDefs.BookmarkView) async -> Bool)? = nil,
    onScrollOffsetChanged: ((CGFloat) -> Void)? = nil,
    scrollsToTop: Bool = true,
    scrollPositionKey: String? = nil,
    scrollToTopRequestID: Int = 0,
    appState: AppState? = nil,
    accessibilityIdentifier: String? = nil,
    @ViewBuilder rowView: @escaping (AppBskyBookmarkDefs.BookmarkView) -> some View
  ) {
    self.init(
      entries: bookmarks.map { .bookmark(EquatableBox($0)) },
      headerView: headerView,
      pinnedHeaderView: pinnedHeaderView,
      rowView: { entry in
        if case .bookmark(let box) = entry { return AnyView(rowView(box.value)) }
        return AnyView(EmptyView())
      },
      emptyView: emptyView, footerView: footerView, hasMore: hasMore, isLoadingMore: isLoadingMore,
      footerState: footerState, onLoadMore: onLoadMore, onRefresh: onRefresh,
      onRemoveBookmark: onRemoveBookmark,
      onScrollOffsetChanged: onScrollOffsetChanged, scrollsToTop: scrollsToTop,
      scrollPositionKey: scrollPositionKey, scrollToTopRequestID: scrollToTopRequestID,
      appState: appState, accessibilityIdentifier: accessibilityIdentifier
    )
  }

  var body: some View {
    #if os(iOS)
    PostListCollectionRepresentable(list: self)
    #else
    MacOSPostListBody(list: self)
    #endif
  }
}

#if os(macOS)
private struct MacOSPostListBody: View {
  @Environment(\.catbirdTheme) private var theme
  let list: PostListCollectionView

  var body: some View {
    ScrollViewReader { proxy in
      List {
        Color.clear.frame(height: 0).id("post-list-top")
          .listRowInsets(EdgeInsets())
          .listRowSeparator(.hidden)
          .listRowBackground(Color.clear)
        if let headerView = list.headerView {
          headerView
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        }
        if let pinnedHeaderView = list.pinnedHeaderView {
          pinnedHeaderView
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        }
        if list.entries.isEmpty, let emptyView = list.emptyView {
          emptyView
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        }
        ForEach(list.entries) { entry in
          list.rowView(entry)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
              if case .bookmark(let box) = entry, let onRemoveBookmark = list.onRemoveBookmark {
                Button(role: .destructive) {
                  Task { _ = await onRemoveBookmark(box.value) }
                } label: {
                  Label("Remove Bookmark", systemImage: "bookmark.slash")
                }
              }
            }
            .contextMenu {
              if case .bookmark(let box) = entry, let onRemoveBookmark = list.onRemoveBookmark {
                Button(role: .destructive) {
                  Task { _ = await onRemoveBookmark(box.value) }
                } label: {
                  Label("Remove Bookmark", systemImage: "bookmark.slash")
                }
              }
            }
        }
        if let footerView = list.footerView {
          footerView
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        } else if list.footerState == .failed {
          PostListPaginationFooterView(state: .failed) {
            Task { await list.onLoadMore?() }
          }
          .listRowSeparator(.hidden)
          .listRowBackground(Color.clear)
        } else if list.hasMore {
          VStack {
            if list.isLoadingMore {
              ProgressView()
            } else {
              Button("Load More") { Task { await list.onLoadMore?() } }
                .buttonStyle(.catbird(.outline, size: .sm))
            }
          }
          .frame(maxWidth: .infinity)
          .listRowSeparator(.hidden)
          .listRowBackground(Color.clear)
          .task(id: list.entries.last?.id) {
            guard !list.isLoadingMore else { return }
            await list.onLoadMore?()
          }
        }
      }
      .listStyle(.plain)
      .scrollContentBackground(.hidden)
      .background(theme.surface(.canvas))
        .modifier(MacOSRefreshAction { await list.onRefresh?() })
      .accessibilityIdentifier(list.accessibilityIdentifier ?? "post-list")
      .onChange(of: list.scrollToTopRequestID) { _, _ in
        proxy.scrollTo("post-list-top", anchor: .top)
      }
      .onScrollGeometryChange(for: CGFloat.self) { geometry in
        geometry.contentOffset.y + geometry.contentInsets.top
      } action: { _, offset in
        list.onScrollOffsetChanged?(offset)
      }
    }
  }
}
#endif
