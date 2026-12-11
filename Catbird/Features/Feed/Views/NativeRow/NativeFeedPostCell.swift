#if os(iOS)
import AVFoundation
import OSLog
import Petrel
import Synchronization
import UIKit

private let nativeRowLogger = Logger(subsystem: "blue.catbird", category: "NativeFeedRow")

// MARK: - Native Feed Post Cell

/// A feed post drawn in UIKit. Every subview sits at a frame from the row's precomputed
/// `FeedRowLayout`; the cell never measures its content, and its self-sizing height is the
/// layout's height.
///
/// Taps: the avatar opens the profile, a link run opens the link, the action bar and the options
/// button handle their own taps, and a tap anywhere else opens the post. For VoiceOver the content
/// view keeps the hosted row's `post.<uri>` identifier, and the content view, the post text and
/// the author's name offer an "Open post" action. The post text is identified
/// `textAccessibilityIdentifier`, which tells UI tests a native row from a hosted one.
///
/// When the cell is sized to a width its layout was not computed for, it logs a fault and asks
/// the controller for a new layout through `NativeFeedRowActions.layoutWidthChanged`; until then it
/// keeps drawing the old layout.
final class NativeFeedPostCell: UICollectionViewListCell, UIGestureRecognizerDelegate {
  private let avatarView = FeedPostAvatarView()
  private let headerView = FeedPostHeaderLineView()
  private let textView = FeedPostTextView()
  private let actionBar = FeedActionBarView.dequeueReusable()
  private let optionsButton = PostOptionsMenuButtonView.dequeueReusable()
  private let optionsGlyph = UIImageView(image: UIImage(systemName: "ellipsis"))
  private let divider = UIView()
  /// Mirrors hosted `PostView`'s accessibility container frame (`post.<uri>`) when a repost
  /// banner or parent post sits above the main post, so VoiceOver and UI tests observe the exact
  /// `PostView` bounds. Allocated lazily so standard posts avoid an unused view/layer during
  /// cell init and `prepareForReuse()`.
  private var postAccessibilityContainer: UIView?
  private var repostBannerView: FeedPostRepostBannerView?
  private var replyIndicatorView: FeedPostReplyIndicatorView?
  private var parentSectionView: FeedPostParentSectionView?
  private var threadLineView: UIView?
  private var imageGridView: FeedPostImageGridView?
  private var externalEmbedView: FeedPostExternalEmbedView?
  private var quoteCardView: FeedPostQuoteCardView?
  private var videoEmbedView: FeedPostVideoEmbedView?
  private var galleryCarouselView: FeedPostGalleryCarouselView?
  private lazy var rowTap = UITapGestureRecognizer(target: self, action: #selector(openPost(_:)))
  private struct AccessibilityShape: Equatable {
    let hasParent: Bool
    let hasRepost: Bool
    let hasReplyIndicator: Bool
    let hasImageGrid: Bool
    let hasExternalEmbed: Bool
    let hasQuoteCard: Bool
    let hasVideoEmbed: Bool
    let hasGalleryCarousel: Bool
  }

  private let shadowObservation = ShadowObservation()
  private var hasShadowObservation = false
  private var layout: FeedRowLayout?
  private var postBox: NativeFeedRowPostBox?
  private var post: AppBskyFeedDefs.PostView? { postBox?.post }
  private var currentPostID: String?
  private var currentPostURI: String?
  private var currentAuthorDID: String?
  private var currentReposterDID: String?
  private var currentReplyTargetDID: String?
  private var currentPrimaryImages: [AppBskyEmbedImages.ViewImage]?
  private var actions: NativeFeedRowActions?
  private var cachedActionBarActions: FeedActionBarActions?
  private var barState: FeedActionBarState?
  /// The post's counts measured ahead of display, kept for live count updates that leave a count
  /// unchanged.
  private var barCounts: FeedActionBarCounts?
  /// Whether the main post's displayed `barState` currently reflects a modified `PostShadow`,
  /// so `willDisplay` skips `PostView` copies and `actionBar.apply` when no shadow exists.
  private var hasAppliedShadow = false
  private var lastAccessibilityShape: AccessibilityShape?
  /// The options button's own height (`UIButton`'s intrinsic height); it does not change.
  private lazy var optionsButtonIntrinsicHeight = optionsButton.intrinsicContentSize.height
  /// The last width reported through `layoutWidthChanged` for the current configuration.
  private var reportedMismatchWidth: CGFloat?

  /// Cell-owned reusable forwarding closures so `configure` allocates zero closures per dequeue.
  private lazy var avatarTapHandler: () -> Void = { [weak self] in
    guard let self, let did = self.currentAuthorDID, let actions = self.actions else { return }
    actions.openProfile(did)
  }
  private lazy var repostTapHandler: () -> Void = { [weak self] in
    guard let self, let did = self.currentReposterDID, let actions = self.actions else { return }
    actions.openProfile(did)
  }
  private lazy var replyIndicatorTapHandler: () -> Void = { [weak self] in
    guard let self, let did = self.currentReplyTargetDID, let actions = self.actions else { return }
    actions.openProfile(did)
  }
  private lazy var primaryImageSelectHandler: (Int) -> Void = { [weak self] index in
    guard let self, let images = self.currentPrimaryImages, let actions = self.actions else { return }
    let zoomSource = self.imageGridView?.makeZoomSource(for: images)
    let placeholders = self.imageGridView?.displayedImagesByID() ?? [:]
    actions.presentImages(images, index: index, zoomSource: zoomSource, placeholderImages: placeholders)
  }
  private lazy var primaryGallerySelectHandler: (Int) -> Void = { [weak self] index in
    guard let self, let images = self.currentPrimaryImages, let actions = self.actions else { return }
    let zoomSource = self.galleryCarouselView?.makeZoomSource(for: images)
    let placeholders = self.galleryCarouselView?.displayedImagesByID() ?? [:]
    actions.presentImages(images, index: index, zoomSource: zoomSource, placeholderImages: placeholders)
  }
  private lazy var altTextHandler: (String) -> Void = { [weak self] altText in
    self?.actions?.showAltText(altText)
  }
  private lazy var externalLinkHandler: (URL) -> Void = { [weak self] url in
    self?.actions?.openLink(url)
  }
  private lazy var quoteOpenHandler: (ATProtocolURI) -> Void = { [weak self] uri in
    self?.actions?.openPostURI(uri)
  }
  private lazy var quoteImageSelectHandler: (
    [AppBskyEmbedImages.ViewImage], Int, NativeRowMediaZoomSource?, [String: UIImage]
  ) -> Void = { [weak self] images, index, zoomSource, placeholders in
    self?.actions?.presentImages(images, index: index, zoomSource: zoomSource, placeholderImages: placeholders)
  }
  private lazy var primaryFullscreenVideoHandler: (AVPlayer, VideoModel) -> Void = { [weak self] player, model in
    guard let self, let actions = self.actions else { return }
    let zoomSource = self.videoEmbedView?.makeZoomSource(for: model.id)
    actions.presentFullscreenVideo(player: player, model: model, zoomSource: zoomSource)
  }
  private lazy var quoteFullscreenVideoHandler: (
    AVPlayer, VideoModel, NativeRowMediaZoomSource?
  ) -> Void = { [weak self] player, model, zoomSource in
    self?.actions?.presentFullscreenVideo(player: player, model: model, zoomSource: zoomSource)
  }
  private lazy var optionsMenuProvider: () -> [UIMenuElement] = { [weak self] in
    guard let self, let post = self.post, let actions = self.actions else { return [] }
    if let postID = self.currentPostID, let handler = actions.optionsMenuForRow {
      return handler(post, postID, false)
    }
    return actions.optionsMenu(post)
  }
  private lazy var forwardingActionBarActions = FeedActionBarActions(
    reply: { [weak self] in self?.resolvedActionBarActions()?.reply() },
    toggleRepost: { [weak self] in self?.resolvedActionBarActions()?.toggleRepost() },
    quote: { [weak self] in self?.resolvedActionBarActions()?.quote() },
    toggleLike: { [weak self] in self?.resolvedActionBarActions()?.toggleLike() },
    sendViaChat: { [weak self] in self?.resolvedActionBarActions()?.sendViaChat() },
    copyLink: { [weak self] in self?.resolvedActionBarActions()?.copyLink() },
    moreSharing: { [weak self] in self?.resolvedActionBarActions()?.moreSharing() }
  )

  private func resolvedActionBarActions() -> FeedActionBarActions? {
    if let cachedActionBarActions { return cachedActionBarActions }
    guard let post, let actions else { return nil }
    let resolved: FeedActionBarActions
    if let postID = currentPostID, let handler = actions.actionBarForRow {
      resolved = handler(post, postID)
    } else {
      resolved = actions.actionBar(post)
    }
    cachedActionBarActions = resolved
    return resolved
  }

  /// Reuse identifier for direct `UICollectionView` registration (avoids `CellRegistration`
  /// Objective-C bridging overhead on every native cell dequeue).
  static let reuseIdentifier = "NativeFeedPostCell"

  static func reuseIdentifier(for archetype: NativeFeedCellArchetype) -> String {
    archetype.reuseIdentifier
  }

  /// The post text's accessibility identifier; only native rows have it.
  static let textAccessibilityIdentifier = "feedRow.native.text"

  var postURI: String? { currentPostURI ?? post?.uri.uriString() }
  var parentPostURI: String? {
    guard let section = parentSectionView, !section.isHidden else { return nil }
    return section.postURI
  }

  /// Returns the boxed source `PostView` currently displayed by this cell (main post or parent post)
  /// matching `uri`, avoiding value-type copies during coordinator-driven shadow updates.
  func postBoxForShadowUpdate(uri: String) -> NativeFeedRowPostBox? {
    if currentPostURI == uri { return postBox }
    if let section = parentSectionView, !section.isHidden, section.postURI == uri {
      return section.postBoxForShadowUpdate
    }
    return nil
  }

  /// Whether the action bar for `uri` currently displays a modified `PostShadow`.
  func hasAppliedShadow(forURI uri: String) -> Bool {
    if currentPostURI == uri { return hasAppliedShadow }
    if let section = parentSectionView, !section.isHidden, section.postURI == uri {
      return section.hasAppliedShadow
    }
    return false
  }

  /// Returns the source `PostView` currently displayed by this cell (main post or parent post)
  /// matching `uri`, for coordinator-pushed shadow updates.
  func postForShadowUpdate(uri: String) -> AppBskyFeedDefs.PostView? {
    postBoxForShadowUpdate(uri: uri)?.post
  }

  /// Applies a live optimistic shadow update directly to the matching action bar without spawning
  /// per-cell async streams or relayouting the row.
  func applyShadowUpdate(uri: String, merged: AppBskyFeedDefs.PostView, hasShadow: Bool = false) {
    if currentPostURI == uri, let existing = barState {
      hasAppliedShadow = hasShadow
      var state = existing
      state.likeCount = merged.likeCount ?? 0
      state.isLiked = merged.viewer?.like != nil
      state.repostCount = merged.repostCount ?? 0
      state.isReposted = merged.viewer?.repost != nil
      state.replyCount = merged.replyCount ?? 0
      if state != existing {
        barState = state
        actionBar.apply(state, counts: barCounts)
      }
    }
    if let section = parentSectionView, !section.isHidden, section.postURI == uri {
      section.applyShadowUpdate(merged: merged, hasShadow: hasShadow)
    }
  }
  var textViewForTesting: FeedPostTextView { textView }
  var avatarViewForTesting: FeedPostAvatarView { avatarView }
  var headerViewForTesting: FeedPostHeaderLineView { headerView }
  var actionBarForTesting: FeedActionBarView { actionBar }
  var optionsButtonForTesting: PostOptionsMenuButtonView { optionsButton }
  var dividerForTesting: UIView { divider }
  var repostBannerViewForTesting: FeedPostRepostBannerView? { repostBannerView }
  var replyIndicatorViewForTesting: FeedPostReplyIndicatorView? { replyIndicatorView }
  var parentSectionViewForTesting: FeedPostParentSectionView? { parentSectionView }
  var threadLineViewForTesting: UIView? { threadLineView }
  var imageGridViewForTesting: FeedPostImageGridView? { imageGridView }
  var externalEmbedViewForTesting: FeedPostExternalEmbedView? { externalEmbedView }
  var quoteCardViewForTesting: FeedPostQuoteCardView? { quoteCardView }
  var videoEmbedViewForTesting: FeedPostVideoEmbedView? { videoEmbedView }
  var galleryCarouselViewForTesting: FeedPostGalleryCarouselView? { galleryCarouselView }
  var hasOptionsMenuForTesting: Bool { optionsButton.makeItems != nil }

  func didEnterViewport(appSettings: AppSettings) {
    if let videoEmbedView, !videoEmbedView.isHidden {
      videoEmbedView.didEnterViewport(appSettings: appSettings)
    }
    if let quoteCardView, !quoteCardView.isHidden {
      quoteCardView.didEnterViewport(appSettings: appSettings)
    }
    if let parentSectionView, !parentSectionView.isHidden {
      parentSectionView.didEnterViewport(appSettings: appSettings)
    }
  }

  func didLeaveViewport() {
    if let videoEmbedView, !videoEmbedView.isHidden {
      videoEmbedView.didLeaveViewport()
    }
    if let quoteCardView, !quoteCardView.isHidden {
      quoteCardView.didLeaveViewport()
    }
    if let parentSectionView, !parentSectionView.isHidden {
      parentSectionView.didLeaveViewport()
    }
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
    for view in [avatarView, headerView, textView, actionBar, optionsGlyph, optionsButton, divider] as [UIView] {
      contentView.addSubview(view)
    }
    optionsGlyph.contentMode = .center
    textView.accessibilityIdentifier = Self.textAccessibilityIdentifier
    // The hosted row draws the glyph in the environment's font, the system body style.
    optionsGlyph.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .body)
    optionsGlyph.tintColor = .secondaryLabel
    optionsGlyph.isAccessibilityElement = false
    optionsButton.accessibilityLabel = String(localized: "Post Options", comment: "VoiceOver label for the post options menu button")
    // The header spans the content view and positions its labels by the layout's frames;
    // it must not take touches meant for the avatar, text links or the row.
    headerView.isUserInteractionEnabled = false
    divider.backgroundColor = .separator
    rowTap.delegate = self
    contentView.addGestureRecognizer(rowTap)
    // Offered on the elements VoiceOver focuses (the text and the author's name) as well as on
    // the content view, which is a container and not itself an element.
    let openPostAction = UIAccessibilityCustomAction(
      name: String(localized: "Open post", comment: "VoiceOver custom action to open a post's thread")
    ) { [weak self] _ in
      self?.performOpenPost() ?? false
    }
    contentView.accessibilityCustomActions = [openPostAction]
    textView.rowAccessibilityActions = [openPostAction]
    headerView.nameAccessibilityActions = [openPostAction]
    // VoiceOver reads the row in the hosted row's order: the avatar, the header line, the options
    // button that ends it, the text, then the action bar.
    contentView.accessibilityElements = [avatarView, headerView, optionsButton, textView, actionBar]
    lastAccessibilityShape = AccessibilityShape(
      hasParent: false, hasRepost: false, hasReplyIndicator: false,
      hasImageGrid: false, hasExternalEmbed: false, hasQuoteCard: false,
      hasVideoEmbed: false, hasGalleryCarousel: false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  // MARK: - Configuration

  func configure(
    _ content: NativeFeedRowContent, typography: FeedRowTypography, actions: NativeFeedRowActions,
    shadowUpdates: (@Sendable (String) async -> AsyncStream<AppBskyFeedDefs.PostView>)? = nil
  ) {
    layout = content.layout
    postBox = content.postBox
    currentPostID = content.postID
    hasAppliedShadow = content.hasAppliedShadow
    let uri = content.actionBarState.postURI
    currentPostURI = uri
    currentAuthorDID = content.presentation?.authorDID ?? content.post.author.did.didString()
    currentReposterDID = content.repost?.reposterDID
    currentReplyTargetDID = content.replyIndicator?.targetDID
    currentPrimaryImages = nil
    self.actions = actions
    cachedActionBarActions = nil
    reportedMismatchWidth = nil
    let postIdentifier = content.presentation?.contentAccessibilityIdentifier ?? "post.\(uri)"

    // Optional parent post + vertical thread connector line for native 2-post reply context rows.
    let activeParentSection: FeedPostParentSectionView?
    if let parentContent = content.parentPost, let parentLayout = content.layout.parentPostLayout {
      let section = ensureParentSectionView()
      if section.frame != parentLayout.postContainerFrame {
        section.frame = parentLayout.postContainerFrame
      }
      section.configure(
        parentContent,
        postID: content.postID,
        layout: parentLayout,
        typography: typography,
        metadataColor: content.metadataColor,
        cardColors: content.cardColors,
        largerAltTextBadges: content.largerAltTextBadges,
        autoplayVideos: content.autoplayVideos,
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

    // Native rows only show posts whose avatar moderation does not conceal
    // (`NativeFeedRowSupport.classify`), so the author's avatar may be requested.
    let fallbackAvatarName = content.presentation?.avatarAccessibilityLabel == nil
      ? Self.avatarAccessibilityName(for: content.post.author)
      : ""
    avatarView.configure(
      url: content.avatarURL, pointSize: FeedRowMetrics.avatarSize,
      scale: traitCollection.displayScale, accessibilityName: fallbackAvatarName,
      precomputedAccessibilityLabel: content.presentation?.avatarAccessibilityLabel,
      precomputedRequest: content.presentation?.avatarRequest,
      precomputedScale: content.presentation?.avatarRequestScale ?? 0)
    avatarView.onTap = avatarTapHandler
    // `content.verification` already reflects the "hide verification badges" preference.
    headerView.configure(
      content.layout, displayName: content.displayName, handle: content.handle, timeText: content.timeText,
      timeAccessibilityLabel: content.timeAccessibilityLabel, verification: content.verification,
      typography: typography, metadataColor: content.metadataColor, originX: 0, hideVerificationBadges: false,
      isAutomated: content.isAutomated, pronouns: content.pronouns,
      nameAttributedText: content.presentation?.nameAttributedText,
      handleAttributedText: content.presentation?.handleAttributedText,
      timeAttributedText: content.presentation?.timeAttributedText)
    if optionsGlyph.tintColor !== content.metadataColor {
      optionsGlyph.tintColor = content.metadataColor
    }

    let activeReplyIndicator: FeedPostReplyIndicatorView?
    if let indicator = content.replyIndicator, let indicatorFrame = content.layout.replyIndicatorFrame {
      let view = ensureReplyIndicatorView()
      if view.frame != indicatorFrame { view.frame = indicatorFrame }
      view.configure(indicator, typography: typography, metadataColor: content.metadataColor)
      view.onTap = replyIndicatorTapHandler
      if view.isHidden { view.isHidden = false }
      activeReplyIndicator = view
    } else {
      if let view = replyIndicatorView, !view.isHidden {
        view.prepareForReuse()
        view.isHidden = true
      }
      activeReplyIndicator = nil
    }

    textView.attributedText = content.text
    textView.linePlacement = typography.bodyLine
    textView.onOpenLink = actions.openLink
    textView.linkPreviewBrowser = actions.linkPreviewBrowser

    // Optional native embeds (1–4 images, external link card, quote card, video/GIF, or recordWithMedia).
    let activeEmbedFlags = configureEmbed(
      content.embed,
      layout: content.layout.embedLayout,
      typography: typography,
      colors: content.cardColors,
      largerAltTextBadges: content.largerAltTextBadges,
      autoplayVideos: content.autoplayVideos)

    if actionBar.actions == nil {
      actionBar.actions = forwardingActionBarActions
    }
    barState = content.actionBarState
    barCounts = content.actionBarCounts
    actionBar.apply(content.actionBarState, counts: content.actionBarCounts)
    if optionsButton.makeItems == nil {
      optionsButton.makeItems = optionsMenuProvider
    }

    // Update VoiceOver reading order. Only rebuild the bridged `accessibilityElements` array when
    // the active optional subview shape actually changes from the previous configuration.
    let shape = AccessibilityShape(
      hasParent: activeParentSection != nil,
      hasRepost: activeRepostBanner != nil,
      hasReplyIndicator: activeReplyIndicator != nil,
      hasImageGrid: activeEmbedFlags.hasImageGrid,
      hasExternalEmbed: activeEmbedFlags.hasExternalEmbed,
      hasQuoteCard: activeEmbedFlags.hasQuoteCard,
      hasVideoEmbed: activeEmbedFlags.hasVideoEmbed,
      hasGalleryCarousel: activeEmbedFlags.hasGalleryCarousel)
    let shapeChanged = shape != lastAccessibilityShape

    if let activeParentSection {
      let container = ensurePostAccessibilityContainer()
      if container.frame != content.layout.postContainerFrame {
        container.frame = content.layout.postContainerFrame
      }
      container.accessibilityIdentifier = postIdentifier
      if container.isHidden { container.isHidden = false }
      if contentView.accessibilityIdentifier != nil { contentView.accessibilityIdentifier = nil }
      if shapeChanged {
        container.accessibilityElements = buildPostAccessibilityElements(
          replyIndicator: activeReplyIndicator, embedFlags: activeEmbedFlags)
        container.accessibilityCustomActions = contentView.accessibilityCustomActions
        contentView.accessibilityElements = [activeParentSection, container]
      }
    } else if let activeRepostBanner {
      let container = ensurePostAccessibilityContainer()
      if container.frame != content.layout.postContainerFrame {
        container.frame = content.layout.postContainerFrame
      }
      container.accessibilityIdentifier = postIdentifier
      if container.isHidden { container.isHidden = false }
      if contentView.accessibilityIdentifier != nil { contentView.accessibilityIdentifier = nil }
      if shapeChanged {
        container.accessibilityElements = buildPostAccessibilityElements(
          replyIndicator: activeReplyIndicator, embedFlags: activeEmbedFlags)
        container.accessibilityCustomActions = contentView.accessibilityCustomActions
        contentView.accessibilityElements = [activeRepostBanner, container]
      }
    } else {
      if let container = postAccessibilityContainer, !container.isHidden {
        container.isHidden = true
        container.accessibilityIdentifier = nil
        container.accessibilityElements = nil
      }
      contentView.accessibilityIdentifier = postIdentifier
      if shapeChanged {
        contentView.accessibilityElements = buildPostAccessibilityElements(
          replyIndicator: activeReplyIndicator, embedFlags: activeEmbedFlags)
      }
    }
    lastAccessibilityShape = shape

    // Live like/repost counts. When the coordinator drives shadow updates directly (`shadowUpdates == nil`),
    // zero Tasks, AsyncStreams, or Mutex acquisitions happen during scrolling; tests or standalone
    // hosts may still pass a per-cell stream.
    if let shadowUpdates {
      hasShadowObservation = true
      shadowObservation.replace(with: Task { [weak self] in
        for await merged in await shadowUpdates(uri) {
          guard !Task.isCancelled, let self, self.currentPostURI == uri, let existing = self.barState else { return }
          self.hasAppliedShadow = true
          var state = existing
          state.likeCount = merged.likeCount ?? 0
          state.isLiked = merged.viewer?.like != nil
          state.repostCount = merged.repostCount ?? 0
          state.isReposted = merged.viewer?.repost != nil
          state.replyCount = merged.replyCount ?? 0
          if state != existing {
            self.barState = state
            self.actionBar.apply(state, counts: self.barCounts)
          }
        }
      })
    } else if hasShadowObservation {
      hasShadowObservation = false
      shadowObservation.replace(with: nil)
    }
    setNeedsLayout()
  }

  private func buildPostAccessibilityElements(
    replyIndicator: FeedPostReplyIndicatorView?,
    embedFlags: (hasImageGrid: Bool, hasExternalEmbed: Bool, hasQuoteCard: Bool, hasVideoEmbed: Bool, hasGalleryCarousel: Bool)
  ) -> [UIView] {
    var postElements: [UIView] = [avatarView, headerView, optionsButton]
    if let replyIndicator { postElements.append(replyIndicator) }
    postElements.append(textView)
    if embedFlags.hasImageGrid, let imageGridView { postElements.append(imageGridView) }
    if embedFlags.hasGalleryCarousel, let galleryCarouselView { postElements.append(galleryCarouselView) }
    if embedFlags.hasExternalEmbed, let externalEmbedView { postElements.append(externalEmbedView) }
    if embedFlags.hasVideoEmbed, let videoEmbedView { postElements.append(videoEmbedView) }
    if embedFlags.hasQuoteCard, let quoteCardView { postElements.append(quoteCardView) }
    postElements.append(actionBar)
    return postElements
  }

  private func configureEmbed(
    _ embed: NativeFeedRowEmbedContent?,
    layout: FeedRowEmbedLayout?,
    typography: FeedRowTypography,
    colors: NativeFeedRowCardColors,
    largerAltTextBadges: Bool,
    autoplayVideos: Bool
  ) -> (hasImageGrid: Bool, hasExternalEmbed: Bool, hasQuoteCard: Bool, hasVideoEmbed: Bool, hasGalleryCarousel: Bool) {
    switch (embed, layout) {
    case (.images(let imgContent)?, .images(let imgLayout)?):
      hideExternalEmbedIfNeeded()
      hideQuoteCardIfNeeded()
      hideVideoEmbedIfNeeded()
      hideGalleryCarouselIfNeeded()
      let grid = ensureImageGridView()
      currentPrimaryImages = imgContent.images
      if grid.frame != imgLayout.frame { grid.frame = imgLayout.frame }
      grid.configure(
        images: imgContent.images, layout: imgLayout, typography: typography,
        colors: colors, largerAltTextBadges: largerAltTextBadges)
      grid.onSelectImage = primaryImageSelectHandler
      grid.onShowAltText = altTextHandler
      if grid.isHidden { grid.isHidden = false }
      return (true, false, false, false, false)

    case (.external(let extContent)?, .external(let extLayout)?):
      hideImageGridIfNeeded()
      hideQuoteCardIfNeeded()
      hideVideoEmbedIfNeeded()
      hideGalleryCarouselIfNeeded()
      let card = ensureExternalEmbedView()
      if card.frame != extLayout.frame { card.frame = extLayout.frame }
      card.configure(extContent, layout: extLayout, typography: typography, colors: colors)
      card.onOpenLink = externalLinkHandler
      card.linkPreviewBrowser = actions?.linkPreviewBrowser
      if card.isHidden { card.isHidden = false }
      return (false, true, false, false, false)

    case (.quote(let quoteContent)?, .quote(let quoteLayout)?):
      hideImageGridIfNeeded()
      hideExternalEmbedIfNeeded()
      hideVideoEmbedIfNeeded()
      hideGalleryCarouselIfNeeded()
      let card = ensureQuoteCardView()
      if card.frame != quoteLayout.frame { card.frame = quoteLayout.frame }
      card.configure(
        quoteContent, layout: quoteLayout, typography: typography,
        colors: colors, largerAltTextBadges: largerAltTextBadges, autoplayVideos: autoplayVideos)
      card.onOpenQuotedPost = quoteOpenHandler
      card.onSelectQuotedImageWithZoom = quoteImageSelectHandler
      card.onShowAltText = altTextHandler
      card.onOpenLink = externalLinkHandler
      card.onOpenFullscreenVideoWithZoom = quoteFullscreenVideoHandler
      card.linkPreviewBrowser = actions?.linkPreviewBrowser
      if card.isHidden { card.isHidden = false }
      return (false, false, true, false, false)

    case (.recordWithMedia(let mediaContent, let quoteContent)?,
          .recordWithMedia(let mediaLayout, let quoteLayout)?):
      hideExternalEmbedIfNeeded()
      hideVideoEmbedIfNeeded()
      hideGalleryCarouselIfNeeded()
      let grid = ensureImageGridView()
      currentPrimaryImages = mediaContent.images
      if grid.frame != mediaLayout.frame { grid.frame = mediaLayout.frame }
      grid.configure(
        images: mediaContent.images, layout: mediaLayout, typography: typography,
        colors: colors, largerAltTextBadges: largerAltTextBadges)
      grid.onSelectImage = primaryImageSelectHandler
      grid.onShowAltText = altTextHandler
      if grid.isHidden { grid.isHidden = false }

      let card = ensureQuoteCardView()
      if card.frame != quoteLayout.frame { card.frame = quoteLayout.frame }
      card.configure(
        quoteContent, layout: quoteLayout, typography: typography,
        colors: colors, largerAltTextBadges: largerAltTextBadges, autoplayVideos: autoplayVideos)
      card.onOpenQuotedPost = quoteOpenHandler
      card.onSelectQuotedImageWithZoom = quoteImageSelectHandler
      card.onShowAltText = altTextHandler
      card.onOpenLink = externalLinkHandler
      card.onOpenFullscreenVideoWithZoom = quoteFullscreenVideoHandler
      card.linkPreviewBrowser = actions?.linkPreviewBrowser
      if card.isHidden { card.isHidden = false }
      return (true, false, true, false, false)

    case (.video(let videoContent)?, .video(let videoFrame)?):
      hideImageGridIfNeeded()
      hideExternalEmbedIfNeeded()
      hideQuoteCardIfNeeded()
      hideGalleryCarouselIfNeeded()
      let videoView = ensureVideoEmbedView()
      if videoView.frame != videoFrame { videoView.frame = videoFrame }
      videoView.configure(
        videoContent, targetSize: videoFrame.size, typography: typography,
        colors: colors, autoplayVideos: autoplayVideos, largerAltTextBadges: largerAltTextBadges)
      videoView.onOpenFullscreenVideo = primaryFullscreenVideoHandler
      if videoView.isHidden { videoView.isHidden = false }
      return (false, false, false, true, false)

    case (.recordWithVideo(let videoContent, let quoteContent)?,
          .recordWithVideo(let videoFrame, let quoteLayout)?):
      hideImageGridIfNeeded()
      hideExternalEmbedIfNeeded()
      hideGalleryCarouselIfNeeded()
      let videoView = ensureVideoEmbedView()
      if videoView.frame != videoFrame { videoView.frame = videoFrame }
      videoView.configure(
        videoContent, targetSize: videoFrame.size, typography: typography,
        colors: colors, autoplayVideos: autoplayVideos, largerAltTextBadges: largerAltTextBadges)
      videoView.onOpenFullscreenVideo = primaryFullscreenVideoHandler
      if videoView.isHidden { videoView.isHidden = false }

      let card = ensureQuoteCardView()
      if card.frame != quoteLayout.frame { card.frame = quoteLayout.frame }
      card.configure(
        quoteContent, layout: quoteLayout, typography: typography,
        colors: colors, largerAltTextBadges: largerAltTextBadges, autoplayVideos: autoplayVideos)
      card.onOpenQuotedPost = quoteOpenHandler
      card.onSelectQuotedImageWithZoom = quoteImageSelectHandler
      card.onShowAltText = altTextHandler
      card.onOpenLink = externalLinkHandler
      card.onOpenFullscreenVideoWithZoom = quoteFullscreenVideoHandler
      card.linkPreviewBrowser = actions?.linkPreviewBrowser
      if card.isHidden { card.isHidden = false }
      return (false, false, true, true, false)

    case (.recordWithExternal(let extContent, let quoteContent)?,
          .recordWithExternal(let extLayout, let quoteLayout)?):
      hideImageGridIfNeeded()
      hideVideoEmbedIfNeeded()
      hideGalleryCarouselIfNeeded()
      let extCard = ensureExternalEmbedView()
      if extCard.frame != extLayout.frame { extCard.frame = extLayout.frame }
      extCard.configure(extContent, layout: extLayout, typography: typography, colors: colors)
      extCard.onOpenLink = externalLinkHandler
      extCard.linkPreviewBrowser = actions?.linkPreviewBrowser
      if extCard.isHidden { extCard.isHidden = false }

      let card = ensureQuoteCardView()
      if card.frame != quoteLayout.frame { card.frame = quoteLayout.frame }
      card.configure(
        quoteContent, layout: quoteLayout, typography: typography,
        colors: colors, largerAltTextBadges: largerAltTextBadges, autoplayVideos: autoplayVideos)
      card.onOpenQuotedPost = quoteOpenHandler
      card.onSelectQuotedImageWithZoom = quoteImageSelectHandler
      card.onShowAltText = altTextHandler
      card.onOpenLink = externalLinkHandler
      card.onOpenFullscreenVideoWithZoom = quoteFullscreenVideoHandler
      card.linkPreviewBrowser = actions?.linkPreviewBrowser
      if card.isHidden { card.isHidden = false }
      return (false, true, true, false, false)

    case (.galleryCarousel(let galleryContent)?, .galleryCarousel(let galleryFrame)?):
      hideImageGridIfNeeded()
      hideExternalEmbedIfNeeded()
      hideQuoteCardIfNeeded()
      hideVideoEmbedIfNeeded()
      let carousel = ensureGalleryCarouselView()
      currentPrimaryImages = galleryContent.images
      if carousel.frame != galleryFrame { carousel.frame = galleryFrame }
      carousel.configure(
        images: galleryContent.images, height: galleryFrame.height,
        typography: typography, colors: colors)
      carousel.onSelectImage = primaryGallerySelectHandler
      if carousel.isHidden { carousel.isHidden = false }
      return (false, false, false, false, true)

    case (.recordWithGallery(let galleryContent, let quoteContent)?,
          .recordWithGallery(let galleryFrame, let quoteLayout)?):
      hideImageGridIfNeeded()
      hideExternalEmbedIfNeeded()
      hideVideoEmbedIfNeeded()
      let carousel = ensureGalleryCarouselView()
      currentPrimaryImages = galleryContent.images
      if carousel.frame != galleryFrame { carousel.frame = galleryFrame }
      carousel.configure(
        images: galleryContent.images, height: galleryFrame.height,
        typography: typography, colors: colors)
      carousel.onSelectImage = primaryGallerySelectHandler
      if carousel.isHidden { carousel.isHidden = false }

      let card = ensureQuoteCardView()
      if card.frame != quoteLayout.frame { card.frame = quoteLayout.frame }
      card.configure(
        quoteContent, layout: quoteLayout, typography: typography,
        colors: colors, largerAltTextBadges: largerAltTextBadges, autoplayVideos: autoplayVideos)
      card.onOpenQuotedPost = quoteOpenHandler
      card.onSelectQuotedImageWithZoom = quoteImageSelectHandler
      card.onShowAltText = altTextHandler
      card.onOpenLink = externalLinkHandler
      card.onOpenFullscreenVideoWithZoom = quoteFullscreenVideoHandler
      card.linkPreviewBrowser = actions?.linkPreviewBrowser
      if card.isHidden { card.isHidden = false }
      return (false, false, true, false, true)

    default:
      hideImageGridIfNeeded()
      hideExternalEmbedIfNeeded()
      hideQuoteCardIfNeeded()
      hideVideoEmbedIfNeeded()
      hideGalleryCarouselIfNeeded()
      return (false, false, false, false, false)
    }
  }

  private func ensureRepostBannerView() -> FeedPostRepostBannerView {
    if let repostBannerView { return repostBannerView }
    let view = FeedPostRepostBannerView()
    // Keep behind `avatarView` so the banner's expanded vertical touch target never steals taps
    // aimed at the author's avatar below.
    contentView.insertSubview(view, belowSubview: avatarView)
    repostBannerView = view
    return view
  }

  private func ensureReplyIndicatorView() -> FeedPostReplyIndicatorView {
    if let replyIndicatorView { return replyIndicatorView }
    let view = FeedPostReplyIndicatorView()
    contentView.insertSubview(view, belowSubview: textView)
    replyIndicatorView = view
    return view
  }

  private func ensureParentSectionView() -> FeedPostParentSectionView {
    if let parentSectionView { return parentSectionView }
    let view = FeedPostParentSectionView()
    contentView.insertSubview(view, belowSubview: avatarView)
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

  private func ensureImageGridView() -> FeedPostImageGridView {
    if let imageGridView { return imageGridView }
    let view = FeedPostImageGridView()
    contentView.addSubview(view)
    imageGridView = view
    return view
  }

  private func ensureExternalEmbedView() -> FeedPostExternalEmbedView {
    if let externalEmbedView { return externalEmbedView }
    let view = FeedPostExternalEmbedView()
    contentView.addSubview(view)
    externalEmbedView = view
    return view
  }

  private func ensureQuoteCardView() -> FeedPostQuoteCardView {
    if let quoteCardView { return quoteCardView }
    let view = FeedPostQuoteCardView()
    contentView.addSubview(view)
    quoteCardView = view
    return view
  }

  private func ensureVideoEmbedView() -> FeedPostVideoEmbedView {
    if let videoEmbedView { return videoEmbedView }
    let view = FeedPostVideoEmbedView()
    contentView.addSubview(view)
    videoEmbedView = view
    return view
  }

  private func ensureGalleryCarouselView() -> FeedPostGalleryCarouselView {
    if let galleryCarouselView { return galleryCarouselView }
    let view = FeedPostGalleryCarouselView()
    contentView.addSubview(view)
    galleryCarouselView = view
    return view
  }

  private func hideImageGridIfNeeded() {
    if let view = imageGridView, !view.isHidden {
      view.prepareForReuse()
      view.isHidden = true
    }
  }

  private func hideExternalEmbedIfNeeded() {
    if let view = externalEmbedView, !view.isHidden {
      view.prepareForReuse()
      view.isHidden = true
    }
  }

  private func hideQuoteCardIfNeeded() {
    if let view = quoteCardView, !view.isHidden {
      view.prepareForReuse()
      view.isHidden = true
    }
  }

  private func hideVideoEmbedIfNeeded() {
    if let view = videoEmbedView, !view.isHidden {
      view.prepareForReuse()
      view.isHidden = true
    }
  }

  private func hideGalleryCarouselIfNeeded() {
    if let view = galleryCarouselView, !view.isHidden {
      view.prepareForReuse()
      view.isHidden = true
    }
  }

  /// The next `configure` replaces everything the previous post showed; the text in particular
  /// is not cleared here, since `configure` always sets it. A cell that is not configured after
  /// reuse is cleared with `clearContent()`.
  override func prepareForReuse() {
    super.prepareForReuse()
    if hasShadowObservation {
      hasShadowObservation = false
      shadowObservation.replace(with: nil)
    }
    avatarView.prepareForCellReuse()
    if let banner = repostBannerView, !banner.isHidden {
      banner.prepareForReuse()
      banner.isHidden = true
    }
    if let indicator = replyIndicatorView, !indicator.isHidden {
      indicator.prepareForReuse()
      indicator.isHidden = true
    }
    if let section = parentSectionView, !section.isHidden {
      section.prepareForReuse()
      section.isHidden = true
    }
    if let line = threadLineView, !line.isHidden {
      line.isHidden = true
    }
    if let grid = imageGridView, !grid.isHidden {
      grid.prepareForReuse()
      grid.isHidden = true
    }
    if let external = externalEmbedView, !external.isHidden {
      external.prepareForReuse()
      external.isHidden = true
    }
    if let quote = quoteCardView, !quote.isHidden {
      quote.prepareForReuse()
      quote.isHidden = true
    }
    if let video = videoEmbedView, !video.isHidden {
      video.prepareForReuse()
      video.isHidden = true
    }
    if let carousel = galleryCarouselView, !carousel.isHidden {
      carousel.prepareForReuse()
      carousel.isHidden = true
    }
    textView.onOpenLink = nil
    textView.linkPreviewBrowser = nil
    actionBar.actions = nil
    cachedActionBarActions = nil
    optionsButton.makeItems = nil
    if contentView.accessibilityIdentifier != nil {
      contentView.accessibilityIdentifier = nil
    }
    if let container = postAccessibilityContainer, !container.isHidden {
      container.isHidden = true
      container.accessibilityIdentifier = nil
      container.accessibilityElements = nil
      lastAccessibilityShape = nil
    }
    postBox = nil
    currentPostID = nil
    currentPostURI = nil
    currentAuthorDID = nil
    currentReposterDID = nil
    currentReplyTargetDID = nil
    currentPrimaryImages = nil
    layout = nil
    actions = nil
    barState = nil
    barCounts = nil
    hasAppliedShadow = false
    reportedMismatchWidth = nil
  }

  /// Removes the previous post's text from a reused cell that cannot be configured, so it never
  /// shows a post it no longer belongs to.
  func clearContent() {
    textView.attributedText = nil
    avatarView.prepareForReuse()
    imageGridView?.clearImages()
    externalEmbedView?.clearImages()
    quoteCardView?.clearImages()
    videoEmbedView?.clearImages()
    galleryCarouselView?.clearImages()
    parentSectionView?.clearContent()
  }

  /// The name VoiceOver reads for the avatar, as `AuthorAvatarColumn` builds it: the display
  /// name, or "@handle" when there is none.
  private static func avatarAccessibilityName(for author: AppBskyActorDefs.ProfileViewBasic) -> String {
    if let displayName = author.displayName, !displayName.isEmpty { return displayName }
    return "@\(author.handle.description)"
  }

  // MARK: - Layout

  override func preferredLayoutAttributesFitting(
    _ layoutAttributes: UICollectionViewLayoutAttributes
  ) -> UICollectionViewLayoutAttributes {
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
       abs(cellWidth - collectionView.bounds.width) < 1 {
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
         threadLineView.frame != lineFrame {
        threadLineView.frame = lineFrame
      }
      if let container = postAccessibilityContainer, container.frame != layout.postContainerFrame {
        container.frame = layout.postContainerFrame
      }
    } else if let bannerFrame = layout.repostBannerFrame, let repostBannerView, !repostBannerView.isHidden {
      if repostBannerView.frame != bannerFrame {
        repostBannerView.frame = bannerFrame
      }
      if let container = postAccessibilityContainer, container.frame != layout.postContainerFrame {
        container.frame = layout.postContainerFrame
      }
    }
    if avatarView.frame != layout.avatarFrame { avatarView.frame = layout.avatarFrame }
    if headerView.frame != contentView.bounds { headerView.frame = contentView.bounds }
    if let indicatorFrame = layout.replyIndicatorFrame, let replyIndicatorView, !replyIndicatorView.isHidden,
       replyIndicatorView.frame != indicatorFrame {
      replyIndicatorView.frame = indicatorFrame
    }
    if textView.frame != layout.textFrame { textView.frame = layout.textFrame }
    if let embedLayout = layout.embedLayout {
      switch embedLayout {
      case .images(let images):
        if let imageGridView, imageGridView.frame != images.frame { imageGridView.frame = images.frame }
      case .external(let external):
        if let externalEmbedView, externalEmbedView.frame != external.frame { externalEmbedView.frame = external.frame }
      case .quote(let quote):
        if let quoteCardView, quoteCardView.frame != quote.frame { quoteCardView.frame = quote.frame }
      case .recordWithMedia(let media, let quote):
        if let imageGridView, imageGridView.frame != media.frame { imageGridView.frame = media.frame }
        if let quoteCardView, quoteCardView.frame != quote.frame { quoteCardView.frame = quote.frame }
      case .video(let videoFrame):
        if let videoEmbedView, videoEmbedView.frame != videoFrame { videoEmbedView.frame = videoFrame }
      case .recordWithVideo(let videoFrame, let quote):
        if let videoEmbedView, videoEmbedView.frame != videoFrame { videoEmbedView.frame = videoFrame }
        if let quoteCardView, quoteCardView.frame != quote.frame { quoteCardView.frame = quote.frame }
      case .recordWithExternal(let external, let quote):
        if let externalEmbedView, externalEmbedView.frame != external.frame { externalEmbedView.frame = external.frame }
        if let quoteCardView, quoteCardView.frame != quote.frame { quoteCardView.frame = quote.frame }
      case .galleryCarousel(let galleryFrame):
        if let galleryCarouselView, galleryCarouselView.frame != galleryFrame {
          galleryCarouselView.frame = galleryFrame
        }
      case .recordWithGallery(let galleryFrame, let quote):
        if let galleryCarouselView, galleryCarouselView.frame != galleryFrame {
          galleryCarouselView.frame = galleryFrame
        }
        if let quoteCardView, quoteCardView.frame != quote.frame { quoteCardView.frame = quote.frame }
      }
    }
    if actionBar.frame != layout.actionBarFrame { actionBar.frame = layout.actionBarFrame }
    if optionsGlyph.frame != layout.optionsButtonFrame { optionsGlyph.frame = layout.optionsButtonFrame }
    // The hosted row overlays the padded glyph with this button, which SwiftUI sizes to the glyph's
    // width and the button's intrinsic height: the touch area reaches a few points above and below.
    let glyph = layout.optionsButtonFrame
    let buttonHeight = max(glyph.height, optionsButtonIntrinsicHeight)
    let optionsButtonFrame = glyph.insetBy(dx: 0, dy: (glyph.height - buttonHeight) / 2)
    if optionsButton.frame != optionsButtonFrame { optionsButton.frame = optionsButtonFrame }
    if divider.frame != layout.dividerFrame { divider.frame = layout.dividerFrame }
    if !isAwaitingHorizontalSafeAreaPropagation {
      checkLayoutWidth(contentView.bounds.width)
    }
  }

  /// Reports, once per width and configuration, that the cell is sized to a width its layout was
  /// not computed for: its frames would run past a narrower cell or leave a wider one partly
  /// empty. Zero widths (a cell not sized yet) are ignored.
  private func checkLayoutWidth(_ width: CGFloat) {
    guard let layout, let postBox, let actions, width > 0 else { return }
    let tolerance = 1 / max(traitCollection.displayScale, 1)
    guard abs(width - layout.width) > tolerance, reportedMismatchWidth != width else { return }
    reportedMismatchWidth = width
    nativeRowLogger.fault(
      "Native feed row sized to \(Double(width), privacy: .public) pt with a layout for \(Double(layout.width), privacy: .public) pt")
    if let postID = currentPostID, let handler = actions.layoutWidthChangedForRow {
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
    if let parentSectionView, !parentSectionView.isHidden, parentSectionView.frame.contains(point) {
      let local = contentView.convert(point, to: parentSectionView)
      return parentSectionView.tapOpensPost(at: local) ? parentSectionView.post : nil
    }
    guard let hit = contentView.hitTest(point, with: nil) else { return nil }
    if hit.isDescendant(of: avatarView) { return nil }
    if let repostBannerView, !repostBannerView.isHidden, hit.isDescendant(of: repostBannerView) { return nil }
    if let replyIndicatorView, !replyIndicatorView.isHidden, hit.isDescendant(of: replyIndicatorView) { return nil }
    if let imageGridView, !imageGridView.isHidden, hit.isDescendant(of: imageGridView) { return nil }
    if let externalEmbedView, !externalEmbedView.isHidden, hit.isDescendant(of: externalEmbedView) { return nil }
    if let quoteCardView, !quoteCardView.isHidden, hit.isDescendant(of: quoteCardView) { return nil }
    if let videoEmbedView, !videoEmbedView.isHidden, hit.isDescendant(of: videoEmbedView) { return nil }
    if let galleryCarouselView, !galleryCarouselView.isHidden, hit.isDescendant(of: galleryCarouselView) { return nil }
    var view: UIView? = hit
    while let current = view, current !== contentView {
      if current is UIControl { return nil }
      view = current.superview
    }
    if hit.isDescendant(of: textView) {
      return textView.link(at: contentView.convert(point, to: textView)) == nil ? post : nil
    }
    return post
  }

  override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
    guard gestureRecognizer === rowTap else { return super.gestureRecognizerShouldBegin(gestureRecognizer) }
    return tapOpensPost(at: gestureRecognizer.location(in: contentView))
  }

  @objc private func openPost(_ recognizer: UITapGestureRecognizer) {
    guard let target = tapTargetPost(at: recognizer.location(in: contentView)), let actions else { return }
    actions.openPost(target)
  }

  private func performOpenPost() -> Bool {
    guard let post, let actions else { return false }
    actions.openPost(post)
    return true
  }
}

// MARK: - Shadow Observation

/// Owns the task that applies a post's live counts. A separate `Sendable` object so the task is
/// also cancelled when the cell is deallocated: the cell's own `deinit` is not isolated to the
/// main actor and cannot read the cell's state.
private final class ShadowObservation: Sendable {
  private let task = Mutex<Task<Void, Never>?>(nil)

  /// Cancels the current task and keeps `new` in its place.
  func replace(with new: Task<Void, Never>?) {
    task.withLock { current in
      current?.cancel()
      current = new
    }
  }

  deinit {
    task.withLock { $0?.cancel() }
  }
}
#endif
