#if os(iOS)
  import OSLog
  import Petrel
  import UIKit

  private let nativeRowLogger = Logger(subsystem: "blue.catbird", category: "NativeFeedRow")

  // MARK: - Native Feed Post Cell

  /// A feed post drawn in UIKit. Every subview sits at a frame from the row's precomputed
  /// `FeedRowLayout`; the cell never measures its content, and its self-sizing height is the
  /// layout's height.
  ///
  /// Taps: the avatar opens the profile, a link run opens the link, the action bar and the options
  /// button handle their own taps, and a tap anywhere else opens the post. For VoiceOver the content
  /// view keeps the SwiftUI row's `post.<uri>` identifier, and the content view, the post text and
  /// the author's name offer an "Open post" action. The post text is identified
  /// `textAccessibilityIdentifier`.
  ///
  /// When the cell is sized to a width its layout was not computed for, it logs a fault and asks
  /// the controller for a new layout through `NativeFeedRowActions.layoutWidthChanged`; until then it
  /// keeps drawing the old layout.
  final class NativeFeedPostCell: UICollectionViewListCell, UIGestureRecognizerDelegate {
    private let sectionController = NativePostSectionController(section: .main)
    private let divider = UIView()
    /// Mirrors hosted `PostView`'s accessibility container frame (`post.<uri>`) when a repost
    /// banner or parent post sits above the main post, so VoiceOver and UI tests observe the exact
    /// `PostView` bounds. Allocated lazily so standard posts avoid an unused view/layer during
    /// cell init and `prepareForReuse()`.
    private var postAccessibilityContainer: UIView?
    private var repostBannerView: FeedPostRepostBannerView?
    private var parentSectionView: FeedPostParentSectionView?
    private var threadLineView: UIView?
    private var pinnedBannerView: FeedPostRepostBannerView?
    /// The posts and notices above the parent post, from the top of the row. Kept for reuse; only the
    /// first ones a row needs are shown.
    private var earlierSections: [FeedPostParentSectionView] = []
    private var earlierThreadLines: [UIView] = []
    private var earlierNotices: [FeedRowLeafView] = []
    private var smartFilterMark: FeedPostSmartFilterMarkView?
    private lazy var rowTap = UITapGestureRecognizer(target: self, action: #selector(openPost(_:)))

    private var layout: FeedRowLayout?
    private var currentReposterDID: String?
    /// The cell stands for an entry that cannot be read (`showNothing()`).
    private var isEmpty = false
    private var actions: NativeFeedRowActions?
    /// The last width reported through `layoutWidthChanged` for the current configuration.
    private var reportedMismatchWidth: CGFloat?
    /// Last AppIntents entity URI applied to `appEntityIdentifier`, so reconfiguring a cell for the
    /// same post skips rebuilding the `EntityIdentifier` and mutating UIKit's annotation storage.
    var appliedEntityURI: String?
    var hasAppliedEntityAnnotation = false

    /// Cell-owned reusable forwarding closure so `configure` allocates zero closures per dequeue.
    private lazy var repostTapHandler: () -> Void = { [weak self] in
      guard let self, let did = self.currentReposterDID, let actions = self.actions else { return }
      actions.openProfile(did)
    }

    /// Reuse identifier for direct `UICollectionView` registration (avoids `CellRegistration`
    /// Objective-C bridging overhead on every native cell dequeue).
    static let reuseIdentifier = "NativeFeedPostCell"

    static func reuseIdentifier(for archetype: NativeFeedCellArchetype) -> String {
      archetype.reuseIdentifier
    }

    /// The post text's accessibility identifier.
    static let textAccessibilityIdentifier = NativePostSectionController.textAccessibilityIdentifier

    var postURI: String? { sectionController.postURI }
    /// The feed item the cell shows.
    var rowID: String? { sectionController.currentPostID }
    var parentPostURI: String? {
      guard let section = parentSectionView, !section.isHidden else { return nil }
      return section.postURI
    }
    /// The posts the cell shows above its own: the parent and those further up the thread.
    private var visibleSections: [FeedPostParentSectionView] {
      (earlierSections + [parentSectionView].compactMap { $0 }).filter { !$0.isHidden }
    }
    /// The AT URIs of every post the cell shows.
    var shownPostURIs: [String] { [postURI].compactMap { $0 } + visibleSections.compactMap(\.postURI) }

    /// Returns the boxed source `PostView` currently displayed by this cell (main post or parent post)
    /// matching `uri`, avoiding value-type copies during coordinator-driven shadow updates.
    func postBoxForShadowUpdate(uri: String) -> NativeFeedRowPostBox? {
      if sectionController.matchesPostURI(uri) { return sectionController.postBox }
      return visibleSections.first { $0.postURI == uri }?.postBoxForShadowUpdate
    }

    /// Whether the action bar for `uri` currently displays a modified `PostShadow`.
    func hasAppliedShadow(forURI uri: String) -> Bool {
      if sectionController.matchesPostURI(uri) { return sectionController.hasAppliedShadow }
      return visibleSections.first { $0.postURI == uri }?.hasAppliedShadow ?? false
    }

    /// Returns the source `PostView` currently displayed by this cell (main post or parent post)
    /// matching `uri`, for coordinator-pushed shadow updates.
    func postForShadowUpdate(uri: String) -> AppBskyFeedDefs.PostView? {
      postBoxForShadowUpdate(uri: uri)?.post
    }

    /// Applies a live optimistic shadow update directly to the matching action bar without spawning
    /// per-cell async streams or relayouting the row.
    func applyShadowUpdate(uri: String, merged: AppBskyFeedDefs.PostView, hasShadow: Bool = false) {
      if sectionController.matchesPostURI(uri) {
        sectionController.applyShadowUpdate(merged: merged, hasShadow: hasShadow)
      }
      for section in visibleSections where section.postURI == uri {
        section.applyShadowUpdate(merged: merged, hasShadow: hasShadow)
      }
    }

    var textViewForTesting: FeedPostTextView { sectionController.textView }
    var avatarViewForTesting: FeedPostAvatarView { sectionController.avatarView }
    var headerViewForTesting: FeedPostHeaderLineView { sectionController.headerView }
    var actionBarForTesting: FeedActionBarView { sectionController.actionBar }
    var optionsButtonForTesting: PostOptionsMenuButtonView { sectionController.optionsButton }
    var dividerForTesting: UIView { divider }
    var repostBannerViewForTesting: FeedPostRepostBannerView? { repostBannerView }
    var replyIndicatorViewForTesting: FeedPostReplyIndicatorView? { sectionController.replyIndicatorView }
    // periphery:ignore - verified by FeedPostLanguageLineTests.
    var languageLineViewForTesting: FeedPostLanguageLineView? { sectionController.languageLineView }
    var parentSectionViewForTesting: FeedPostParentSectionView? { parentSectionView }
    var threadLineViewForTesting: UIView? { threadLineView }
    var smartFilterMarkForTesting: FeedPostSmartFilterMarkView? { smartFilterMark }
    var imageGridViewForTesting: FeedPostImageGridView? { sectionController.imageGridView }
    var externalEmbedViewForTesting: FeedPostExternalEmbedView? { sectionController.externalEmbedView }
    var quoteCardViewForTesting: FeedPostQuoteCardView? { sectionController.quoteCardView }
    var videoEmbedViewForTesting: FeedPostVideoEmbedView? { sectionController.videoEmbedView }
    var galleryCarouselViewForTesting: FeedPostGalleryCarouselView? { sectionController.galleryCarouselView }
    // The SwiftUI views the cell shows, from top to bottom of the row's posts.
    // periphery:ignore - verified by the native row tests.
    var leafIDsForTesting: [FeedRowLeafID] {
      earlierNotices.compactMap(\.leafID) + visibleSections.flatMap(\.leafIDsForTesting)
        + sectionController.leafIDsForTesting
    }
    // periphery:ignore - verified by FeedRowPostTypesTests.
    var earlierSectionsForTesting: [FeedPostParentSectionView] { earlierSections.filter { !$0.isHidden } }
    // periphery:ignore - verified by FeedRowPostTypesTests.
    var pinnedBannerViewForTesting: FeedPostRepostBannerView? { pinnedBannerView }
    // periphery:ignore - verified by FeedRowPostTypesTests.
    var readingTimeLabelForTesting: UILabel? { sectionController.readingTimeLabel }
    var hasOptionsMenuForTesting: Bool { sectionController.hasOptionsMenu }

    func didEnterViewport(appSettings: AppSettings) {
      sectionController.didEnterViewport(appSettings: appSettings)
      for section in visibleSections { section.didEnterViewport(appSettings: appSettings) }
    }

    func didLeaveViewport() {
      sectionController.didLeaveViewport()
      for section in visibleSections { section.didLeaveViewport() }
    }

    override init(frame: CGRect) {
      super.init(frame: frame)
      CollectionViewCellResizeAnchor.disableImplicitLayerAnimations(on: self)
      automaticallyUpdatesContentConfiguration = false
      automaticallyUpdatesBackgroundConfiguration = false
      layoutMargins = .zero
      directionalLayoutMargins = .zero
      backgroundConfiguration = .clear()
      selectedBackgroundView = nil
      sectionController.mount(in: contentView)
      contentView.addSubview(divider)
      divider.backgroundColor = .separator
      rowTap.delegate = self
      contentView.addGestureRecognizer(rowTap)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: - Configuration

    func configure(
      _ content: NativeFeedRowContent, typography: FeedRowTypography, actions: NativeFeedRowActions,
      shadowUpdates: (@Sendable (String) async -> AsyncStream<AppBskyFeedDefs.PostView>)? = nil
    ) {
      layout = content.layout
      if isEmpty {
        isEmpty = false
        contentView.isHidden = false
      }
      currentReposterDID = content.repost?.reposterDID
      self.actions = actions
      reportedMismatchWidth = nil

      let earlierElements = configureEarlier(
        content, typography: typography, actions: actions, shadowUpdates: shadowUpdates)

      // Optional parent post + vertical thread connector line for native 2-post reply context rows.
      let activeParentSection: FeedPostParentSectionView?
      if let parentContent = content.parentPost, let parentLayout = content.layout.parentPostLayout {
        let section = ensureParentSectionView()
        if section.frame != parentLayout.postContainerFrame {
          section.frame = parentLayout.postContainerFrame
        }
        section.configure(
          NativePostSectionContent(parentContent: parentContent, from: content),
          layout: parentLayout,
          typography: typography,
          actions: actions,
          shadowUpdates: shadowUpdates)
        if section.isHidden { section.isHidden = false }
        activeParentSection = section

        if let lineFrame = content.layout.threadLineFrame, lineFrame.height > 0 {
          let line = ensureThreadLineView()
          if line.frame != lineFrame { line.frame = lineFrame }
          if line.isHidden { line.isHidden = false }
        } else if let line = threadLineView, !line.isHidden {
          line.isHidden = true
        }
      } else {
        if let section = parentSectionView, !section.isHidden {
          section.prepareForReuse()
          section.isHidden = true
        }
        if let line = threadLineView, !line.isHidden {
          line.isHidden = true
        }
        activeParentSection = nil
      }

      // Optional repost banner above the post.
      let activeRepostBanner: FeedPostRepostBannerView?
      if let repost = content.repost, content.layout.repostBannerFrame != nil {
        let banner = ensureRepostBannerView()
        banner.configure(
          repost,
          typography: typography,
          metadataColor: content.metadataColor,
          accentColor: content.cardColors.accentChrome)
        banner.onTap = repostTapHandler
        if banner.isHidden { banner.isHidden = false }
        activeRepostBanner = banner
      } else {
        if let banner = repostBannerView, !banner.isHidden {
          banner.prepareForReuse()
          banner.isHidden = true
        }
        activeRepostBanner = nil
      }
      let activePinnedBanner = configurePinnedBanner(content, typography: typography)

      let postIdentifier = sectionController.configure(
        NativePostSectionContent(rowContent: content),
        context: NativePostSectionConfigureContext(
          layout: content.layout.postSectionLayout,
          origin: .zero,
          typography: typography,
          displayScale: traitCollection.displayScale,
          actions: actions,
          shadowUpdates: shadowUpdates
        )
      )

      // Update VoiceOver reading order. Only rebuild the bridged `accessibilityElements` array when
      // the active optional subview shape actually changes from the previous configuration.
      if let activeParentSection {
        let container = ensurePostAccessibilityContainer()
        if container.frame != content.layout.postContainerFrame {
          container.frame = content.layout.postContainerFrame
        }
        container.accessibilityIdentifier = postIdentifier
        if container.isHidden { container.isHidden = false }
        if contentView.accessibilityIdentifier != nil { contentView.accessibilityIdentifier = nil }
        if sectionController.applyAccessibilityIfNeeded(to: container, hasParent: true) {
          container.accessibilityCustomActions = contentView.accessibilityCustomActions
        }
      } else if activeRepostBanner != nil || activePinnedBanner != nil || !earlierElements.isEmpty {
        let container = ensurePostAccessibilityContainer()
        if container.frame != content.layout.postContainerFrame {
          container.frame = content.layout.postContainerFrame
        }
        container.accessibilityIdentifier = postIdentifier
        if container.isHidden { container.isHidden = false }
        if contentView.accessibilityIdentifier != nil { contentView.accessibilityIdentifier = nil }
        if sectionController.applyAccessibilityIfNeeded(to: container, hasRepost: true) {
          container.accessibilityCustomActions = contentView.accessibilityCustomActions
        }
      } else {
        if let container = postAccessibilityContainer, !container.isHidden {
          container.isHidden = true
          container.accessibilityIdentifier = nil
          container.accessibilityElements = nil
        }
        contentView.accessibilityIdentifier = postIdentifier
        sectionController.applyAccessibilityIfNeeded(to: contentView)
      }
      if let container = postAccessibilityContainer, !container.isHidden {
        let elements: [UIView] =
          [activeRepostBanner, activePinnedBanner].compactMap { $0 } + earlierElements
          + [activeParentSection].compactMap { $0 } + [container]
        let shown = contentView.accessibilityElements?.compactMap { $0 as? UIView } ?? []
        if shown.count != elements.count || !zip(shown, elements).allSatisfy({ $0 === $1 }) {
          contentView.accessibilityElements = elements
        }
      }

      configureSmartFilterMark(content, typography: typography)
      setNeedsLayout()
    }

    /// The sparkles a post shows while the reader's Smart Filters look at it. They sit over the row,
    /// so the row keeps its height and its content when the answer arrives.
    private func configureSmartFilterMark(_ content: NativeFeedRowContent, typography: FeedRowTypography) {
      guard content.isSmartFilterPending else {
        smartFilterMark?.stop()
        return
      }
      let mark = smartFilterMark ?? FeedPostSmartFilterMarkView()
      if smartFilterMark == nil {
        contentView.addSubview(mark)
        smartFilterMark = mark
      }
      mark.show(postID: content.postID ?? content.post.uri.uriString(), font: typography.languageLabel)
    }

    private func configurePinnedBanner(
      _ content: NativeFeedRowContent, typography: FeedRowTypography
    ) -> FeedPostRepostBannerView? {
      guard let pinned = content.pinned, let frame = content.layout.pinnedBannerFrame else {
        pinnedBannerView?.isHidden = true
        return nil
      }
      let banner = pinnedBannerView ?? FeedPostRepostBannerView()
      if pinnedBannerView == nil {
        contentView.insertSubview(banner, belowSubview: sectionController.avatarView)
        pinnedBannerView = banner
      }
      banner.configure(
        pinned, typography: typography, metadataColor: content.metadataColor,
        accentColor: content.cardColors.accentChrome)
      banner.frame = frame
      banner.isHidden = false
      return banner
    }

    /// Shows what stands above the parent post, and returns it in reading order.
    private func configureEarlier(
      _ content: NativeFeedRowContent, typography: FeedRowTypography, actions: NativeFeedRowActions,
      shadowUpdates: (@Sendable (String) async -> AsyncStream<AppBskyFeedDefs.PostView>)?
    ) -> [UIView] {
      var elements: [UIView] = []
      var sectionCount = 0
      var lineCount = 0
      var noticeCount = 0
      for (position, (item, layout)) in zip(content.earlier, content.layout.earlierLayouts).enumerated() {
        switch item {
        case .post(let post):
          guard let sectionLayout = layout.section else { continue }
          let section = Self.reusedView(sectionCount, in: &earlierSections, host: contentView)
          sectionCount += 1
          section.section = .earlier(position)
          section.frame = sectionLayout.postContainerFrame
          section.configure(
            NativePostSectionContent(parentContent: post, from: content), layout: sectionLayout,
            typography: typography, actions: actions, shadowUpdates: shadowUpdates)
          section.isHidden = false
          elements.append(section)
          if let frame = layout.threadLineFrame, frame.height > 0 {
            let line = Self.reusedView(lineCount, in: &earlierThreadLines, host: contentView)
            lineCount += 1
            line.backgroundColor = .systemGray4
            line.isUserInteractionEnabled = false
            line.frame = frame
            line.isHidden = false
          }
        case .notice(let leaf):
          guard let frame = layout.noticeFrame else { continue }
          let notice = Self.reusedView(noticeCount, in: &earlierNotices, host: contentView)
          noticeCount += 1
          notice.frame = frame
          notice.show(leaf)
          elements.append(notice)
        }
      }
      hideEarlier(sectionsFrom: sectionCount, linesFrom: lineCount, noticesFrom: noticeCount)
      return elements
    }

    private static func reusedView<View: UIView>(_ index: Int, in views: inout [View], host: UIView) -> View {
      if index < views.count { return views[index] }
      let view = View(frame: .zero)
      host.insertSubview(view, at: 0)
      views.append(view)
      return view
    }

    private func hideEarlier(sectionsFrom sections: Int = 0, linesFrom lines: Int = 0, noticesFrom notices: Int = 0) {
      for section in earlierSections.dropFirst(sections) where !section.isHidden {
        section.prepareForReuse()
        section.isHidden = true
      }
      for line in earlierThreadLines.dropFirst(lines) { line.isHidden = true }
      for notice in earlierNotices.dropFirst(notices) where notice.leafID != nil { notice.clear() }
    }

    private func ensureRepostBannerView() -> FeedPostRepostBannerView {
      if let repostBannerView { return repostBannerView }
      let view = FeedPostRepostBannerView()
      // Keep behind `avatarView` so the banner's expanded vertical touch target never steals taps
      // aimed at the author's avatar below.
      contentView.insertSubview(view, belowSubview: sectionController.avatarView)
      repostBannerView = view
      return view
    }

    private func ensureParentSectionView() -> FeedPostParentSectionView {
      if let parentSectionView { return parentSectionView }
      let view = FeedPostParentSectionView()
      contentView.insertSubview(view, belowSubview: sectionController.avatarView)
      parentSectionView = view
      return view
    }

    private func ensurePostAccessibilityContainer() -> UIView {
      if let postAccessibilityContainer { return postAccessibilityContainer }
      let view = UIView()
      view.isUserInteractionEnabled = false
      view.isHidden = true
      contentView.insertSubview(view, at: 0)
      postAccessibilityContainer = view
      return view
    }

    private func ensureThreadLineView() -> UIView {
      if let threadLineView { return threadLineView }
      let view = UIView()
      view.backgroundColor = .systemGray4
      view.isUserInteractionEnabled = false
      view.isAccessibilityElement = false
      contentView.insertSubview(view, at: 0)
      threadLineView = view
      return view
    }

    /// The next `configure` replaces everything the previous post showed; the text in particular
    /// is not cleared here, since `configure` always sets it. A cell that is not configured after
    /// reuse is cleared with `clearContent()`.
    override func prepareForReuse() {
      super.prepareForReuse()
      sectionController.prepareForReuse()
      if let banner = repostBannerView, !banner.isHidden {
        banner.prepareForReuse()
        banner.isHidden = true
      }
      if let section = parentSectionView, !section.isHidden {
        section.prepareForReuse()
        section.isHidden = true
      }
      if let line = threadLineView, !line.isHidden {
        line.isHidden = true
      }
      pinnedBannerView?.isHidden = true
      hideEarlier()
      if let container = postAccessibilityContainer, !container.isHidden {
        container.isHidden = true
        container.accessibilityIdentifier = nil
        container.accessibilityElements = nil
        sectionController.resetAccessibilityShape()
      }
      smartFilterMark?.stop()
      currentReposterDID = nil
      layout = nil
      actions = nil
      reportedMismatchWidth = nil
    }

    /// Leaves the cell empty, as thin as a divider, for an entry that cannot be read.
    func showNothing() {
      clearContent()
      isEmpty = true
      contentView.isHidden = true
      if #available(anyAppleOS 26.0, *) { appEntityIdentifier = nil }
      hasAppliedEntityAnnotation = false
    }

    /// Removes the previous post's text from a reused cell that cannot be configured, so it never
    /// shows a post it no longer belongs to.
    func clearContent() {
      sectionController.clearContent()
      parentSectionView?.clearContent()
      hideEarlier()
    }

    // MARK: - Layout

    override func preferredLayoutAttributesFitting(
      _ layoutAttributes: UICollectionViewLayoutAttributes
    ) -> UICollectionViewLayoutAttributes {
      if isEmpty {
        layoutAttributes.size.height = 1
        return layoutAttributes
      }
      guard let layout else { return super.preferredLayoutAttributesFitting(layoutAttributes) }
      // A width the layout was not computed for is reported; the height stays the layout's until
      // the controller reconfigures the item with a layout for the new width.
      checkLayoutWidth(contentWidth(forCellWidth: layoutAttributes.size.width))
      let attributes = layoutAttributes
      attributes.size.height = layout.height
      return attributes
    }

    /// The width `contentView` occupies inside a cell `cellWidth` wide. `UICollectionViewListCell`
    /// insets `contentView` horizontally by the cell's horizontal `safeAreaInsets`, so in landscape
    /// on devices with side safe areas `layoutAttributes.size.width` (the outer cell width) is wider
    /// than `contentView.bounds.width`. During safe-area propagation or initial self-sizing, the
    /// owning collection view's `safeAreaInsets` can update before the cell receives its own, so
    /// prefer the collection view's horizontal safe area when the cell spans the collection view's
    /// width.
    private func contentWidth(forCellWidth cellWidth: CGFloat) -> CGFloat {
      guard cellWidth > 0 else { return 0 }
      let insets: UIEdgeInsets
      if let collectionView = superview as? UICollectionView,
        abs(cellWidth - collectionView.bounds.width) < 1
      {
        insets = collectionView.safeAreaInsets
      } else {
        insets = safeAreaInsets
      }
      return max(0, cellWidth - max(0, insets.left) - max(0, insets.right))
    }

    /// Whether this full-width cell's horizontal `safeAreaInsets` have not yet caught up with its
    /// owning collection view's during safe-area propagation. While propagating, `contentView` still
    /// reflects the previous safe area and must not be reported as a width mismatch.
    private var isAwaitingHorizontalSafeAreaPropagation: Bool {
      guard let collectionView = superview as? UICollectionView,
        abs(bounds.width - collectionView.bounds.width) < 1
      else { return false }
      let cellLeft = max(0, safeAreaInsets.left)
      let cellRight = max(0, safeAreaInsets.right)
      let collectionLeft = max(0, collectionView.safeAreaInsets.left)
      let collectionRight = max(0, collectionView.safeAreaInsets.right)
      return abs(cellLeft - collectionLeft) > 0.5 || abs(cellRight - collectionRight) > 0.5
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      guard let layout else { return }
      if let parentLayout = layout.parentPostLayout, let parentSectionView, !parentSectionView.isHidden {
        if parentSectionView.frame != parentLayout.postContainerFrame {
          parentSectionView.frame = parentLayout.postContainerFrame
        }
        if let lineFrame = layout.threadLineFrame, let threadLineView, !threadLineView.isHidden,
          threadLineView.frame != lineFrame
        {
          threadLineView.frame = lineFrame
        }
      }
      if let bannerFrame = layout.repostBannerFrame, let repostBannerView, !repostBannerView.isHidden,
        repostBannerView.frame != bannerFrame
      {
        repostBannerView.frame = bannerFrame
      }
      if let container = postAccessibilityContainer, !container.isHidden,
        container.frame != layout.postContainerFrame
      {
        container.frame = layout.postContainerFrame
      }
      sectionController.layoutSubviews()
      if divider.frame != layout.dividerFrame { divider.frame = layout.dividerFrame }
      if let smartFilterMark, !smartFilterMark.isHidden {
        smartFilterMark.place(inWidth: contentView.bounds.width)
      }
      if !isAwaitingHorizontalSafeAreaPropagation {
        checkLayoutWidth(contentView.bounds.width)
      }
    }

    /// Reports, once per width and configuration, that the cell is sized to a width its layout was
    /// not computed for: its frames would run past a narrower cell or leave a wider one partly
    /// empty. Zero widths (a cell not sized yet) are ignored.
    private func checkLayoutWidth(_ width: CGFloat) {
      guard let layout, let postBox = sectionController.postBox, let actions, width > 0 else { return }
      let tolerance = 1 / max(traitCollection.displayScale, 1)
      guard abs(width - layout.width) > tolerance, reportedMismatchWidth != width else { return }
      reportedMismatchWidth = width
      nativeRowLogger.fault(
        "Native feed row sized to \(Double(width), privacy: .public) pt with a layout for \(Double(layout.width), privacy: .public) pt"
      )
      if let postID = sectionController.currentPostID, let handler = actions.layoutWidthChangedForRow {
        handler(postID, width)
      } else {
        actions.layoutWidthChanged(postBox.post, width)
      }
    }

    // MARK: - Opening the Post

    /// Whether a tap at `point` (content view coordinates) opens a post (either the parent post or
    /// the main post). Taps on avatars, repost banner, embeds, controls (action bar buttons, options
    /// buttons), and text links belong to them.
    func tapOpensPost(at point: CGPoint) -> Bool {
      tapTargetPost(at: point) != nil
    }

    /// The post opened by a tap at `point` (content view coordinates), or `nil` when the tap belongs
    /// to an interactive child control, avatar, embed, or text link.
    func tapTargetPost(at point: CGPoint) -> AppBskyFeedDefs.PostView? {
      if let section = visibleSections.first(where: { $0.frame.contains(point) }) {
        let local = contentView.convert(point, to: section)
        return section.tapOpensPost(at: local) ? section.post : nil
      }
      if earlierNotices.contains(where: { $0.leafID != nil && $0.frame.contains(point) }) { return nil }
      return sectionController.tapOpensPost(at: point, excluding: repostBannerView) ? sectionController.post : nil
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
      guard gestureRecognizer === rowTap else { return super.gestureRecognizerShouldBegin(gestureRecognizer) }
      return tapOpensPost(at: gestureRecognizer.location(in: contentView))
    }

    @objc private func openPost(_ recognizer: UITapGestureRecognizer) {
      guard let target = tapTargetPost(at: recognizer.location(in: contentView)), let actions else { return }
      actions.openPost(target)
    }
  }
#endif
