#if os(iOS)
import Petrel
import Synchronization
import UIKit

// MARK: - Feed Post Parent Section View

/// Pure UIKit parent post section stacked above the main post in a native 2-post reply context row
/// (`EnhancedFeedPost.FeedStandardThread` -> `FeedParentPostRow`).
///
/// Framed to `FeedRowPostSectionLayout.postContainerFrame` so its accessibility container carries
/// `post.<parent.uri>` at the exact bounds of the hosted SwiftUI `PostView`, and its subviews sit
/// at precomputed frames offset into this view's local coordinates without measuring.
final class FeedPostParentSectionView: UIView {
  private let avatarView = FeedPostAvatarView()
  private let headerView = FeedPostHeaderLineView()
  private let textView = FeedPostTextView()
  private let actionBar = FeedActionBarView.dequeueReusable()
  private let optionsButton = PostOptionsMenuButtonView.dequeueReusable()
  private let optionsGlyph = UIImageView(image: UIImage(systemName: "ellipsis"))
  private var replyIndicatorView: FeedPostReplyIndicatorView?
  private var imageGridView: FeedPostImageGridView?
  private var externalEmbedView: FeedPostExternalEmbedView?
  private var quoteCardView: FeedPostQuoteCardView?

  private let shadowObservation = ParentShadowObservation()
  private var sectionLayout: FeedRowPostSectionLayout?
  private(set) var post: AppBskyFeedDefs.PostView?
  private var currentPostURI: String?
  private var currentAuthorDID: String?
  private var currentReplyTargetDID: String?
  private var currentPrimaryImages: [AppBskyEmbedImages.ViewImage]?
  private var actions: NativeFeedRowActions?
  private var cachedActionBarActions: FeedActionBarActions?
  private var barState: FeedActionBarState?
  private var barCounts: FeedActionBarCounts?
  private lazy var optionsButtonIntrinsicHeight = optionsButton.intrinsicContentSize.height

  private lazy var avatarTapHandler: () -> Void = { [weak self] in
    guard let self, let did = self.currentAuthorDID, let actions = self.actions else { return }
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

  var postURI: String? { currentPostURI ?? post?.uri.uriString() }

  func applyShadowUpdate(merged: AppBskyFeedDefs.PostView) {
    guard var state = barState else { return }
    state.likeCount = merged.likeCount ?? 0
    state.isLiked = merged.viewer?.like != nil
    state.repostCount = merged.repostCount ?? 0
    state.isReposted = merged.viewer?.repost != nil
    state.replyCount = merged.replyCount ?? 0
    barState = state
    actionBar.apply(state, counts: barCounts)
  }

  var avatarViewForTesting: FeedPostAvatarView { avatarView }
  var headerViewForTesting: FeedPostHeaderLineView { headerView }
  var textViewForTesting: FeedPostTextView { textView }
  var actionBarForTesting: FeedActionBarView { actionBar }
  var optionsButtonForTesting: PostOptionsMenuButtonView { optionsButton }
  var replyIndicatorViewForTesting: FeedPostReplyIndicatorView? { replyIndicatorView }
  var imageGridViewForTesting: FeedPostImageGridView? { imageGridView }
  var externalEmbedViewForTesting: FeedPostExternalEmbedView? { externalEmbedView }
  var quoteCardViewForTesting: FeedPostQuoteCardView? { quoteCardView }

  override init(frame: CGRect) {
    super.init(frame: frame)
    for view in [avatarView, headerView, textView, actionBar, optionsGlyph, optionsButton] as [UIView] {
      addSubview(view)
    }
    optionsGlyph.contentMode = .center
    optionsGlyph.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .body)
    optionsGlyph.tintColor = .secondaryLabel
    optionsGlyph.isAccessibilityElement = false
    optionsButton.accessibilityLabel = String(
      localized: "Post Options", comment: "VoiceOver label for the post options menu button")
    textView.accessibilityIdentifier = NativeFeedPostCell.textAccessibilityIdentifier
    headerView.isUserInteractionEnabled = false

    let openParentAction = UIAccessibilityCustomAction(
      name: String(localized: "Open post", comment: "VoiceOver custom action to open a post's thread")
    ) { [weak self] _ in
      self?.performOpenPost() ?? false
    }
    accessibilityCustomActions = [openParentAction]
    textView.rowAccessibilityActions = [openParentAction]
    headerView.nameAccessibilityActions = [openParentAction]
    accessibilityElements = [avatarView, headerView, optionsButton, textView, actionBar]
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func configure(
    _ content: NativeFeedRowContent.ParentPostContent,
    layout: FeedRowPostSectionLayout,
    typography: FeedRowTypography,
    metadataColor: UIColor,
    cardColors: NativeFeedRowCardColors,
    largerAltTextBadges: Bool,
    actions: NativeFeedRowActions,
    shadowUpdates: (@Sendable (String) async -> AsyncStream<AppBskyFeedDefs.PostView>)? = nil
  ) {
    sectionLayout = layout
    post = content.post
    let uri = content.actionBarState.postURI
    currentPostURI = uri
    currentAuthorDID = content.presentation?.authorDID ?? content.post.author.did.didString()
    currentReplyTargetDID = content.replyIndicator?.targetDID
    currentPrimaryImages = nil
    self.actions = actions
    cachedActionBarActions = nil
    accessibilityIdentifier = content.presentation?.contentAccessibilityIdentifier ?? "post.\(uri)"

    let origin = layout.postContainerFrame.origin
    let fallbackAvatarName = content.presentation?.avatarAccessibilityLabel == nil
      ? Self.avatarAccessibilityName(for: content.post.author)
      : ""
    avatarView.configure(
      url: content.avatarURL, pointSize: FeedRowMetrics.avatarSize,
      scale: traitCollection.displayScale, accessibilityName: fallbackAvatarName,
      precomputedAccessibilityLabel: content.presentation?.avatarAccessibilityLabel)
    avatarView.onTap = avatarTapHandler

    headerView.configure(
      nameFrame: layout.nameFrame, badgeFrame: layout.badgeFrame, pronounsFrame: layout.pronounsFrame,
      handleFrame: layout.handleFrame, timeFrame: layout.timeFrame, displayName: content.displayName,
      handle: content.handle, timeText: content.timeText,
      timeAccessibilityLabel: content.timeAccessibilityLabel, verification: content.verification,
      pronouns: content.pronouns, typography: typography, metadataColor: metadataColor,
      origin: origin, hideVerificationBadges: false,
      nameAttributedText: content.presentation?.nameAttributedText,
      handleAttributedText: content.presentation?.handleAttributedText,
      timeAttributedText: content.presentation?.timeAttributedText)

    if optionsGlyph.tintColor !== metadataColor {
      optionsGlyph.tintColor = metadataColor
    }

    let activeReplyIndicator: FeedPostReplyIndicatorView?
    if let indicator = content.replyIndicator, let indicatorFrame = layout.replyIndicatorFrame {
      let view = ensureReplyIndicatorView()
      view.frame = indicatorFrame.offsetBy(dx: -origin.x, dy: -origin.y)
      view.configure(indicator, typography: typography, metadataColor: metadataColor)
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

    let activeEmbedViews = configureEmbed(
      content.embed,
      layout: layout.embedLayout,
      origin: origin,
      typography: typography,
      colors: cardColors,
      largerAltTextBadges: largerAltTextBadges)

    actionBar.actions = forwardingActionBarActions
    barState = content.actionBarState
    barCounts = content.actionBarCounts
    actionBar.apply(content.actionBarState, counts: content.actionBarCounts)
    optionsButton.makeItems = optionsMenuProvider

    var elements: [UIView] = [avatarView, headerView, optionsButton]
    if let activeReplyIndicator {
      elements.append(activeReplyIndicator)
    }
    elements.append(textView)
    if !activeEmbedViews.isEmpty {
      elements.append(contentsOf: activeEmbedViews)
    }
    elements.append(actionBar)
    accessibilityElements = elements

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

  func prepareForReuse() {
    shadowObservation.replace(with: nil)
    avatarView.prepareForReuse()
    replyIndicatorView?.prepareForReuse()
    replyIndicatorView?.isHidden = true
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
    accessibilityIdentifier = nil
    post = nil
    currentPostURI = nil
    currentAuthorDID = nil
    currentReplyTargetDID = nil
    currentPrimaryImages = nil
    sectionLayout = nil
    actions = nil
    barState = nil
    barCounts = nil
  }

  func clearContent() {
    textView.attributedText = nil
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    guard let layout = sectionLayout else { return }
    let origin = layout.postContainerFrame.origin
    func local(_ rect: CGRect) -> CGRect {
      rect.offsetBy(dx: -origin.x, dy: -origin.y)
    }

    avatarView.frame = local(layout.avatarFrame)
    headerView.frame = bounds
    if let indicatorFrame = layout.replyIndicatorFrame, let replyIndicatorView, !replyIndicatorView.isHidden {
      replyIndicatorView.frame = local(indicatorFrame)
    }
    textView.frame = local(layout.textFrame)
    if let embedLayout = layout.embedLayout {
      switch embedLayout {
      case .images(let images):
        imageGridView?.frame = local(images.frame)
      case .external(let external):
        externalEmbedView?.frame = local(external.frame)
      case .quote(let quote):
        quoteCardView?.frame = local(quote.frame)
      case .recordWithMedia(let media, let quote):
        imageGridView?.frame = local(media.frame)
        quoteCardView?.frame = local(quote.frame)
      }
    }
    actionBar.frame = local(layout.actionBarFrame)
    let glyph = local(layout.optionsButtonFrame)
    optionsGlyph.frame = glyph
    let buttonHeight = max(glyph.height, optionsButtonIntrinsicHeight)
    optionsButton.frame = glyph.insetBy(dx: 0, dy: (glyph.height - buttonHeight) / 2)
  }

  /// Whether a tap at `point` (in this view's local coordinates) opens the parent post.
  func tapOpensPost(at point: CGPoint) -> Bool {
    guard let hit = hitTest(point, with: nil) else { return false }
    if hit.isDescendant(of: avatarView) { return false }
    if let replyIndicatorView, !replyIndicatorView.isHidden, hit.isDescendant(of: replyIndicatorView) { return false }
    if let imageGridView, !imageGridView.isHidden, hit.isDescendant(of: imageGridView) { return false }
    if let externalEmbedView, !externalEmbedView.isHidden, hit.isDescendant(of: externalEmbedView) { return false }
    if let quoteCardView, !quoteCardView.isHidden, hit.isDescendant(of: quoteCardView) { return false }
    var view: UIView? = hit
    while let current = view, current !== self {
      if current is UIControl { return false }
      view = current.superview
    }
    if hit.isDescendant(of: textView) {
      return textView.link(at: convert(point, to: textView)) == nil
    }
    return true
  }

  private func performOpenPost() -> Bool {
    guard let post, let actions else { return false }
    actions.openPost(post)
    return true
  }

  private func configureEmbed(
    _ embed: NativeFeedRowEmbedContent?,
    layout: FeedRowEmbedLayout?,
    origin: CGPoint,
    typography: FeedRowTypography,
    colors: NativeFeedRowCardColors,
    largerAltTextBadges: Bool
  ) -> [UIView] {
    func local(_ rect: CGRect) -> CGRect {
      rect.offsetBy(dx: -origin.x, dy: -origin.y)
    }

    var active: [UIView] = []
    switch (embed, layout) {
    case (.images(let imgContent)?, .images(let imgLayout)?):
      hideExternalEmbedIfNeeded()
      hideQuoteCardIfNeeded()
      let grid = ensureImageGridView()
      currentPrimaryImages = imgContent.images
      grid.frame = local(imgLayout.frame)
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
      card.frame = local(extLayout.frame)
      card.configure(extContent, layout: extLayout, typography: typography, colors: colors)
      card.onOpenLink = externalLinkHandler
      card.linkPreviewBrowser = actions?.linkPreviewBrowser
      if card.isHidden { card.isHidden = false }
      active.append(card)

    case (.quote(let quoteContent)?, .quote(let quoteLayout)?):
      hideImageGridIfNeeded()
      hideExternalEmbedIfNeeded()
      let card = ensureQuoteCardView()
      card.frame = local(quoteLayout.frame)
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
      grid.frame = local(mediaLayout.frame)
      grid.configure(
        images: mediaContent.images, layout: mediaLayout, typography: typography,
        colors: colors, largerAltTextBadges: largerAltTextBadges)
      grid.onSelectImage = primaryImageSelectHandler
      grid.onShowAltText = altTextHandler
      if grid.isHidden { grid.isHidden = false }

      let card = ensureQuoteCardView()
      card.frame = local(quoteLayout.frame)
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

  private func ensureReplyIndicatorView() -> FeedPostReplyIndicatorView {
    if let replyIndicatorView { return replyIndicatorView }
    let view = FeedPostReplyIndicatorView()
    insertSubview(view, belowSubview: textView)
    replyIndicatorView = view
    return view
  }

  private func ensureImageGridView() -> FeedPostImageGridView {
    if let imageGridView { return imageGridView }
    let view = FeedPostImageGridView()
    addSubview(view)
    imageGridView = view
    return view
  }

  private func ensureExternalEmbedView() -> FeedPostExternalEmbedView {
    if let externalEmbedView { return externalEmbedView }
    let view = FeedPostExternalEmbedView()
    addSubview(view)
    externalEmbedView = view
    return view
  }

  private func ensureQuoteCardView() -> FeedPostQuoteCardView {
    if let quoteCardView { return quoteCardView }
    let view = FeedPostQuoteCardView()
    addSubview(view)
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

  private static func avatarAccessibilityName(for author: AppBskyActorDefs.ProfileViewBasic) -> String {
    if let displayName = author.displayName, !displayName.isEmpty { return displayName }
    return "@\(author.handle.description)"
  }
}

private final class ParentShadowObservation: Sendable {
  private let task = Mutex<Task<Void, Never>?>(nil)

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
