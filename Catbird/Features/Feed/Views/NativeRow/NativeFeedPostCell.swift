#if os(iOS)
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
  /// `PostView` bounds.
  private let postAccessibilityContainer = UIView()
  private var repostBannerView: FeedPostRepostBannerView?
  private var replyIndicatorView: FeedPostReplyIndicatorView?
  private var parentSectionView: FeedPostParentSectionView?
  private var threadLineView: UIView?
  private var imageGridView: FeedPostImageGridView?
  private var externalEmbedView: FeedPostExternalEmbedView?
  private var quoteCardView: FeedPostQuoteCardView?
  private lazy var rowTap = UITapGestureRecognizer(target: self, action: #selector(openPost(_:)))
  private let shadowObservation = ShadowObservation()
  private var layout: FeedRowLayout?
  private var post: AppBskyFeedDefs.PostView?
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
    actions.openImages(images, index)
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
  private lazy var quoteImageSelectHandler: ([AppBskyEmbedImages.ViewImage], Int) -> Void = { [weak self] images, index in
    self?.actions?.openImages(images, index)
  }
  private lazy var optionsMenuProvider: () -> [UIMenuElement] = { [weak self] in
    guard let self, let post = self.post, let actions = self.actions else { return [] }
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
    let resolved = actions.actionBar(post)
    cachedActionBarActions = resolved
    return resolved
  }

  /// Reuse identifier for direct `UICollectionView` registration (avoids `CellRegistration`
  /// Objective-C bridging overhead on every native cell dequeue).
  static let reuseIdentifier = "NativeFeedPostCell"

  /// The post text's accessibility identifier; only native rows have it.
  static let textAccessibilityIdentifier = "feedRow.native.text"

  var postURI: String? { currentPostURI ?? post?.uri.uriString() }
  var parentPostURI: String? {
    guard let section = parentSectionView, !section.isHidden else { return nil }
    return section.postURI
  }

  /// Returns the source `PostView` currently displayed by this cell (main post or parent post)
  /// matching `uri`, for coordinator-pushed shadow updates.
  func postForShadowUpdate(uri: String) -> AppBskyFeedDefs.PostView? {
    if currentPostURI == uri { return post }
    if let section = parentSectionView, !section.isHidden, section.postURI == uri {
      return section.post
    }
    return nil
  }

  /// Applies a live optimistic shadow update directly to the matching action bar without spawning
  /// per-cell async streams or relayouting the row.
  func applyShadowUpdate(uri: String, merged: AppBskyFeedDefs.PostView) {
    if currentPostURI == uri, var state = barState {
      state.likeCount = merged.likeCount ?? 0
      state.isLiked = merged.viewer?.like != nil
      state.repostCount = merged.repostCount ?? 0
      state.isReposted = merged.viewer?.repost != nil
      state.replyCount = merged.replyCount ?? 0
      barState = state
      actionBar.apply(state, counts: barCounts)
    }
    if let section = parentSectionView, !section.isHidden, section.postURI == uri {
      section.applyShadowUpdate(merged: merged)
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
  var hasOptionsMenuForTesting: Bool { optionsButton.makeItems != nil }

  override init(frame: CGRect) {
    super.init(frame: frame)
    CollectionViewCellResizeAnchor.disableImplicitLayerAnimations(on: self)
    automaticallyUpdatesContentConfiguration = false
    automaticallyUpdatesBackgroundConfiguration = false
    layoutMargins = .zero
    directionalLayoutMargins = .zero
    backgroundConfiguration = .clear()
    selectedBackgroundView = nil
    for view in [postAccessibilityContainer, avatarView, headerView, textView, actionBar, optionsGlyph, optionsButton, divider] as [UIView] {
      contentView.addSubview(view)
    }
    postAccessibilityContainer.isUserInteractionEnabled = false
    postAccessibilityContainer.isHidden = true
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
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  // MARK: - Configuration

  func configure(
    _ content: NativeFeedRowContent, typography: FeedRowTypography, actions: NativeFeedRowActions,
    shadowUpdates: (@Sendable (String) async -> AsyncStream<AppBskyFeedDefs.PostView>)? = nil
  ) {
    layout = content.layout
    post = content.post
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
      section.frame = parentLayout.postContainerFrame
      section.configure(
        parentContent,
        layout: parentLayout,
        typography: typography,
        metadataColor: content.metadataColor,
        cardColors: content.cardColors,
        largerAltTextBadges: content.largerAltTextBadges,
        actions: actions,
        shadowUpdates: shadowUpdates)
      if section.isHidden { section.isHidden = false }
      activeParentSection = section

      if let lineFrame = content.layout.threadLineFrame, lineFrame.height > 0 {
        let line = ensureThreadLineView()
        line.frame = lineFrame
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
      precomputedAccessibilityLabel: content.presentation?.avatarAccessibilityLabel)
    avatarView.onTap = avatarTapHandler
    // `content.verification` already reflects the "hide verification badges" preference.
    headerView.configure(
      content.layout, displayName: content.displayName, handle: content.handle, timeText: content.timeText,
      timeAccessibilityLabel: content.timeAccessibilityLabel, verification: content.verification,
      typography: typography, metadataColor: content.metadataColor, originX: 0, hideVerificationBadges: false,
      pronouns: content.pronouns,
      nameAttributedText: content.presentation?.nameAttributedText,
      handleAttributedText: content.presentation?.handleAttributedText,
      timeAttributedText: content.presentation?.timeAttributedText)
    if optionsGlyph.tintColor !== content.metadataColor {
      optionsGlyph.tintColor = content.metadataColor
    }

    let activeReplyIndicator: FeedPostReplyIndicatorView?
    if let indicator = content.replyIndicator, let indicatorFrame = content.layout.replyIndicatorFrame {
      let view = ensureReplyIndicatorView()
      view.frame = indicatorFrame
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

    // Optional native embeds (1–4 images, external link card, quote card, or recordWithMedia).
    let activeEmbedViews = configureEmbed(
      content.embed,
      layout: content.layout.embedLayout,
      typography: typography,
      colors: content.cardColors,
      largerAltTextBadges: content.largerAltTextBadges)

    actionBar.actions = forwardingActionBarActions
    barState = content.actionBarState
    barCounts = content.actionBarCounts
    actionBar.apply(content.actionBarState, counts: content.actionBarCounts)
    optionsButton.makeItems = optionsMenuProvider

    // Update VoiceOver reading order. When a repost banner or parent post sits above the main
    // post, place `post.<uri>` on `postAccessibilityContainer` (framed to `layout.postContainerFrame`)
    // so each post keeps its exact hosted `PostView` container bounds.
    var postElements: [UIView] = [avatarView, headerView, optionsButton]
    if let activeReplyIndicator {
      postElements.append(activeReplyIndicator)
    }
    postElements.append(textView)
    if !activeEmbedViews.isEmpty {
      postElements.append(contentsOf: activeEmbedViews)
    }
    postElements.append(actionBar)

    if let activeParentSection {
      postAccessibilityContainer.frame = content.layout.postContainerFrame
      postAccessibilityContainer.accessibilityIdentifier = postIdentifier
      postAccessibilityContainer.accessibilityElements = postElements
      postAccessibilityContainer.accessibilityCustomActions = contentView.accessibilityCustomActions
      if postAccessibilityContainer.isHidden { postAccessibilityContainer.isHidden = false }
      contentView.accessibilityIdentifier = nil
      contentView.accessibilityElements = [activeParentSection, postAccessibilityContainer]
    } else if let activeRepostBanner {
      postAccessibilityContainer.frame = content.layout.postContainerFrame
      postAccessibilityContainer.accessibilityIdentifier = postIdentifier
      postAccessibilityContainer.accessibilityElements = postElements
      postAccessibilityContainer.accessibilityCustomActions = contentView.accessibilityCustomActions
      if postAccessibilityContainer.isHidden { postAccessibilityContainer.isHidden = false }
      contentView.accessibilityIdentifier = nil
      contentView.accessibilityElements = [activeRepostBanner, postAccessibilityContainer]
    } else {
      if !postAccessibilityContainer.isHidden { postAccessibilityContainer.isHidden = true }
      postAccessibilityContainer.accessibilityIdentifier = nil
      postAccessibilityContainer.accessibilityElements = nil
      contentView.accessibilityIdentifier = postIdentifier
      contentView.accessibilityElements = postElements
    }

    // Live like/repost counts. When the coordinator drives shadow updates directly (`shadowUpdates == nil`),
    // zero Tasks or AsyncStreams are allocated during scrolling; tests or standalone hosts may still
    // pass a per-cell stream.
    if let shadowUpdates {
      shadowObservation.replace(with: Task { [weak self] in
        for await merged in await shadowUpdates(uri) {
          guard !Task.isCancelled, let self, self.currentPostURI == uri, var state = self.barState else { return }
          state.likeCount = merged.likeCount ?? 0
          state.isLiked = merged.viewer?.like != nil
          state.repostCount = merged.repostCount ?? 0
          state.isReposted = merged.viewer?.repost != nil
          state.replyCount = merged.replyCount ?? 0
          self.barState = state
          self.actionBar.apply(state, counts: self.barCounts)
        }
      })
    } else {
      shadowObservation.replace(with: nil)
    }
    setNeedsLayout()
  }

  private func configureEmbed(
    _ embed: NativeFeedRowEmbedContent?,
    layout: FeedRowEmbedLayout?,
    typography: FeedRowTypography,
    colors: NativeFeedRowCardColors,
    largerAltTextBadges: Bool
  ) -> [UIView] {
    var active: [UIView] = []
    switch (embed, layout) {
    case (.images(let imgContent)?, .images(let imgLayout)?):
      hideExternalEmbedIfNeeded()
      hideQuoteCardIfNeeded()
      let grid = ensureImageGridView()
      currentPrimaryImages = imgContent.images
      grid.frame = imgLayout.frame
      grid.configure(
        images: imgContent.images, layout: imgLayout, typography: typography,
        colors: colors, largerAltTextBadges: largerAltTextBadges)
      grid.onSelectImage = primaryImageSelectHandler
      grid.onShowAltText = altTextHandler
      if grid.isHidden { grid.isHidden = false }
      active.append(grid)

    case (.external(let extContent)?, .external(let extLayout)?):
      hideImageGridIfNeeded()
      hideQuoteCardIfNeeded()
      let card = ensureExternalEmbedView()
      card.frame = extLayout.frame
      card.configure(extContent, layout: extLayout, typography: typography, colors: colors)
      card.onOpenLink = externalLinkHandler
      card.linkPreviewBrowser = actions?.linkPreviewBrowser
      if card.isHidden { card.isHidden = false }
      active.append(card)

    case (.quote(let quoteContent)?, .quote(let quoteLayout)?):
      hideImageGridIfNeeded()
      hideExternalEmbedIfNeeded()
      let card = ensureQuoteCardView()
      card.frame = quoteLayout.frame
      card.configure(
        quoteContent, layout: quoteLayout, typography: typography,
        colors: colors, largerAltTextBadges: largerAltTextBadges)
      card.onOpenQuotedPost = quoteOpenHandler
      card.onSelectQuotedImage = quoteImageSelectHandler
      card.onShowAltText = altTextHandler
      card.onOpenLink = externalLinkHandler
      card.linkPreviewBrowser = actions?.linkPreviewBrowser
      if card.isHidden { card.isHidden = false }
      active.append(card)

    case (.recordWithMedia(let mediaContent, let quoteContent)?,
          .recordWithMedia(let mediaLayout, let quoteLayout)?):
      hideExternalEmbedIfNeeded()
      let grid = ensureImageGridView()
      currentPrimaryImages = mediaContent.images
      grid.frame = mediaLayout.frame
      grid.configure(
        images: mediaContent.images, layout: mediaLayout, typography: typography,
        colors: colors, largerAltTextBadges: largerAltTextBadges)
      grid.onSelectImage = primaryImageSelectHandler
      grid.onShowAltText = altTextHandler
      if grid.isHidden { grid.isHidden = false }

      let card = ensureQuoteCardView()
      card.frame = quoteLayout.frame
      card.configure(
        quoteContent, layout: quoteLayout, typography: typography,
        colors: colors, largerAltTextBadges: largerAltTextBadges)
      card.onOpenQuotedPost = quoteOpenHandler
      card.onSelectQuotedImage = quoteImageSelectHandler
      card.onShowAltText = altTextHandler
      card.onOpenLink = externalLinkHandler
      card.linkPreviewBrowser = actions?.linkPreviewBrowser
      if card.isHidden { card.isHidden = false }

      active.append(grid)
      active.append(card)

    default:
      hideImageGridIfNeeded()
      hideExternalEmbedIfNeeded()
      hideQuoteCardIfNeeded()
    }
    return active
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

  private func ensureThreadLineView() -> UIView {
    if let threadLineView { return threadLineView }
    let view = UIView()
    view.backgroundColor = .systemGray4
    view.isUserInteractionEnabled = false
    view.isAccessibilityElement = false
    contentView.insertSubview(view, belowSubview: postAccessibilityContainer)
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

  /// The next `configure` replaces everything the previous post showed; the text in particular
  /// is not cleared here, since `configure` always sets it. A cell that is not configured after
  /// reuse is cleared with `clearContent()`.
  override func prepareForReuse() {
    super.prepareForReuse()
    shadowObservation.replace(with: nil)
    avatarView.prepareForReuse()
    repostBannerView?.prepareForReuse()
    repostBannerView?.isHidden = true
    replyIndicatorView?.prepareForReuse()
    replyIndicatorView?.isHidden = true
    parentSectionView?.prepareForReuse()
    parentSectionView?.isHidden = true
    threadLineView?.isHidden = true
    imageGridView?.prepareForReuse()
    imageGridView?.isHidden = true
    externalEmbedView?.prepareForReuse()
    externalEmbedView?.isHidden = true
    quoteCardView?.prepareForReuse()
    quoteCardView?.isHidden = true
    textView.onOpenLink = nil
    textView.linkPreviewBrowser = nil
    actionBar.actions = nil
    cachedActionBarActions = nil
    optionsButton.makeItems = nil
    contentView.accessibilityIdentifier = nil
    postAccessibilityContainer.isHidden = true
    postAccessibilityContainer.accessibilityIdentifier = nil
    postAccessibilityContainer.accessibilityElements = nil
    post = nil
    currentPostURI = nil
    currentAuthorDID = nil
    currentReposterDID = nil
    currentReplyTargetDID = nil
    currentPrimaryImages = nil
    layout = nil
    actions = nil
    barState = nil
    barCounts = nil
    reportedMismatchWidth = nil
  }

  /// Removes the previous post's text from a reused cell that cannot be configured, so it never
  /// shows a post it no longer belongs to.
  func clearContent() {
    textView.attributedText = nil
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
      parentSectionView.frame = parentLayout.postContainerFrame
      if let lineFrame = layout.threadLineFrame, let threadLineView, !threadLineView.isHidden {
        threadLineView.frame = lineFrame
      }
      postAccessibilityContainer.frame = layout.postContainerFrame
    } else if let bannerFrame = layout.repostBannerFrame, let repostBannerView, !repostBannerView.isHidden {
      repostBannerView.frame = bannerFrame
      postAccessibilityContainer.frame = layout.postContainerFrame
    }
    avatarView.frame = layout.avatarFrame
    headerView.frame = contentView.bounds
    if let indicatorFrame = layout.replyIndicatorFrame, let replyIndicatorView, !replyIndicatorView.isHidden {
      replyIndicatorView.frame = indicatorFrame
    }
    textView.frame = layout.textFrame
    if let embedLayout = layout.embedLayout {
      switch embedLayout {
      case .images(let images):
        imageGridView?.frame = images.frame
      case .external(let external):
        externalEmbedView?.frame = external.frame
      case .quote(let quote):
        quoteCardView?.frame = quote.frame
      case .recordWithMedia(let media, let quote):
        imageGridView?.frame = media.frame
        quoteCardView?.frame = quote.frame
      }
    }
    actionBar.frame = layout.actionBarFrame
    optionsGlyph.frame = layout.optionsButtonFrame
    // The hosted row overlays the padded glyph with this button, which SwiftUI sizes to the glyph's
    // width and the button's intrinsic height: the touch area reaches a few points above and below.
    let glyph = layout.optionsButtonFrame
    let buttonHeight = max(glyph.height, optionsButtonIntrinsicHeight)
    optionsButton.frame = glyph.insetBy(dx: 0, dy: (glyph.height - buttonHeight) / 2)
    divider.frame = layout.dividerFrame
    if !isAwaitingHorizontalSafeAreaPropagation {
      checkLayoutWidth(contentView.bounds.width)
    }
  }

  /// Reports, once per width and configuration, that the cell is sized to a width its layout was
  /// not computed for: its frames would run past a narrower cell or leave a wider one partly
  /// empty. Zero widths (a cell not sized yet) are ignored.
  private func checkLayoutWidth(_ width: CGFloat) {
    guard let layout, let post, let actions, width > 0 else { return }
    let tolerance = 1 / max(traitCollection.displayScale, 1)
    guard abs(width - layout.width) > tolerance, reportedMismatchWidth != width else { return }
    reportedMismatchWidth = width
    nativeRowLogger.fault(
      "Native feed row sized to \(Double(width), privacy: .public) pt with a layout for \(Double(layout.width), privacy: .public) pt")
    actions.layoutWidthChanged(post, width)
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
