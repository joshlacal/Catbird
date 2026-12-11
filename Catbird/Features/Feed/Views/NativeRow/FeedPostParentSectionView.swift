#if os(iOS)
import AVFoundation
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
  private var videoEmbedView: FeedPostVideoEmbedView?
  private var galleryCarouselView: FeedPostGalleryCarouselView?

  private struct AccessibilityShape: Equatable {
    let hasReplyIndicator: Bool
    let hasImageGrid: Bool
    let hasExternalEmbed: Bool
    let hasQuoteCard: Bool
    let hasVideoEmbed: Bool
    let hasGalleryCarousel: Bool
  }

  private let shadowObservation = ParentShadowObservation()
  private var hasShadowObservation = false
  private var sectionLayout: FeedRowPostSectionLayout?
  private var postBox: NativeFeedRowPostBox?
  var post: AppBskyFeedDefs.PostView? { postBox?.post }
  private var currentPostID: String?
  private var currentPostURI: String?
  private var currentAuthorDID: String?
  private var currentReplyTargetDID: String?
  private var currentPrimaryImages: [AppBskyEmbedImages.ViewImage]?
  private var actions: NativeFeedRowActions?
  private var cachedActionBarActions: FeedActionBarActions?
  private var barState: FeedActionBarState?
  private var barCounts: FeedActionBarCounts?
  private(set) var hasAppliedShadow = false
  private var lastAccessibilityShape: AccessibilityShape?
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
      return handler(post, postID, true)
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

  var postURI: String? { currentPostURI ?? postBox?.post.uri.uriString() }
  var postBoxForShadowUpdate: NativeFeedRowPostBox? { postBox }

  func applyShadowUpdate(merged: AppBskyFeedDefs.PostView, hasShadow: Bool = false) {
    guard let existing = barState else { return }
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

  var avatarViewForTesting: FeedPostAvatarView { avatarView }
  var headerViewForTesting: FeedPostHeaderLineView { headerView }
  var textViewForTesting: FeedPostTextView { textView }
  var actionBarForTesting: FeedActionBarView { actionBar }
  var optionsButtonForTesting: PostOptionsMenuButtonView { optionsButton }
  var replyIndicatorViewForTesting: FeedPostReplyIndicatorView? { replyIndicatorView }
  var imageGridViewForTesting: FeedPostImageGridView? { imageGridView }
  var externalEmbedViewForTesting: FeedPostExternalEmbedView? { externalEmbedView }
  var quoteCardViewForTesting: FeedPostQuoteCardView? { quoteCardView }
  var videoEmbedViewForTesting: FeedPostVideoEmbedView? { videoEmbedView }
  var galleryCarouselViewForTesting: FeedPostGalleryCarouselView? { galleryCarouselView }

  func didEnterViewport(appSettings: AppSettings) {
    if let videoEmbedView, !videoEmbedView.isHidden {
      videoEmbedView.didEnterViewport(appSettings: appSettings)
    }
    if let quoteCardView, !quoteCardView.isHidden {
      quoteCardView.didEnterViewport(appSettings: appSettings)
    }
  }

  func didLeaveViewport() {
    if let videoEmbedView, !videoEmbedView.isHidden {
      videoEmbedView.didLeaveViewport()
    }
    if let quoteCardView, !quoteCardView.isHidden {
      quoteCardView.didLeaveViewport()
    }
  }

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
    lastAccessibilityShape = AccessibilityShape(
      hasReplyIndicator: false, hasImageGrid: false, hasExternalEmbed: false, hasQuoteCard: false,
      hasVideoEmbed: false, hasGalleryCarousel: false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func configure(
    _ content: NativeFeedRowContent.ParentPostContent,
    postID: String? = nil,
    layout: FeedRowPostSectionLayout,
    typography: FeedRowTypography,
    metadataColor: UIColor,
    cardColors: NativeFeedRowCardColors,
    largerAltTextBadges: Bool,
    autoplayVideos: Bool = true,
    actions: NativeFeedRowActions,
    shadowUpdates: (@Sendable (String) async -> AsyncStream<AppBskyFeedDefs.PostView>)? = nil
  ) {
    sectionLayout = layout
    postBox = content.postBox
    currentPostID = postID
    hasAppliedShadow = content.hasAppliedShadow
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
      precomputedAccessibilityLabel: content.presentation?.avatarAccessibilityLabel,
      precomputedRequest: content.presentation?.avatarRequest,
      precomputedScale: content.presentation?.avatarRequestScale ?? 0)
    avatarView.onTap = avatarTapHandler

    headerView.configure(
      nameFrame: layout.nameFrame, badgeFrame: layout.badgeFrame,
      automationBadgeFrame: layout.automationBadgeFrame, pronounsFrame: layout.pronounsFrame,
      handleFrame: layout.handleFrame, timeFrame: layout.timeFrame, displayName: content.displayName,
      handle: content.handle, timeText: content.timeText,
      timeAccessibilityLabel: content.timeAccessibilityLabel, verification: content.verification,
      isAutomated: content.isAutomated, pronouns: content.pronouns, typography: typography,
      metadataColor: metadataColor, origin: origin, hideVerificationBadges: false,
      nameAttributedText: content.presentation?.nameAttributedText,
      handleAttributedText: content.presentation?.handleAttributedText,
      timeAttributedText: content.presentation?.timeAttributedText)

    if optionsGlyph.tintColor !== metadataColor {
      optionsGlyph.tintColor = metadataColor
    }

    let activeReplyIndicator: FeedPostReplyIndicatorView?
    if let indicator = content.replyIndicator, let indicatorFrame = layout.replyIndicatorFrame {
      let view = ensureReplyIndicatorView()
      let localFrame = indicatorFrame.offsetBy(dx: -origin.x, dy: -origin.y)
      if view.frame != localFrame { view.frame = localFrame }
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

    let embedFlags = configureEmbed(
      content.embed,
      layout: layout.embedLayout,
      origin: origin,
      typography: typography,
      colors: cardColors,
      largerAltTextBadges: largerAltTextBadges,
      autoplayVideos: autoplayVideos)

    if actionBar.actions == nil {
      actionBar.actions = forwardingActionBarActions
    }
    barState = content.actionBarState
    barCounts = content.actionBarCounts
    actionBar.apply(content.actionBarState, counts: content.actionBarCounts)
    if optionsButton.makeItems == nil {
      optionsButton.makeItems = optionsMenuProvider
    }

    let shape = AccessibilityShape(
      hasReplyIndicator: activeReplyIndicator != nil,
      hasImageGrid: embedFlags.hasImageGrid,
      hasExternalEmbed: embedFlags.hasExternalEmbed,
      hasQuoteCard: embedFlags.hasQuoteCard,
      hasVideoEmbed: embedFlags.hasVideoEmbed,
      hasGalleryCarousel: embedFlags.hasGalleryCarousel)
    if shape != lastAccessibilityShape {
      lastAccessibilityShape = shape
      var elements: [UIView] = [avatarView, headerView, optionsButton]
      if let activeReplyIndicator { elements.append(activeReplyIndicator) }
      elements.append(textView)
      if embedFlags.hasImageGrid, let imageGridView { elements.append(imageGridView) }
      if embedFlags.hasGalleryCarousel, let galleryCarouselView { elements.append(galleryCarouselView) }
      if embedFlags.hasExternalEmbed, let externalEmbedView { elements.append(externalEmbedView) }
      if embedFlags.hasVideoEmbed, let videoEmbedView { elements.append(videoEmbedView) }
      if embedFlags.hasQuoteCard, let quoteCardView { elements.append(quoteCardView) }
      elements.append(actionBar)
      accessibilityElements = elements
    }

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

  func prepareForReuse() {
    if hasShadowObservation {
      hasShadowObservation = false
      shadowObservation.replace(with: nil)
    }
    avatarView.prepareForCellReuse()
    if let indicator = replyIndicatorView, !indicator.isHidden {
      indicator.prepareForReuse()
      indicator.isHidden = true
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
    if accessibilityIdentifier != nil {
      accessibilityIdentifier = nil
    }
    postBox = nil
    currentPostID = nil
    currentPostURI = nil
    currentAuthorDID = nil
    currentReplyTargetDID = nil
    currentPrimaryImages = nil
    sectionLayout = nil
    actions = nil
    barState = nil
    barCounts = nil
    hasAppliedShadow = false
  }

  func clearContent() {
    textView.attributedText = nil
    avatarView.prepareForReuse()
    imageGridView?.clearImages()
    externalEmbedView?.clearImages()
    quoteCardView?.clearImages()
    videoEmbedView?.clearImages()
    galleryCarouselView?.clearImages()
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    guard let layout = sectionLayout else { return }
    let origin = layout.postContainerFrame.origin
    func local(_ rect: CGRect) -> CGRect {
      rect.offsetBy(dx: -origin.x, dy: -origin.y)
    }

    let avatarTarget = local(layout.avatarFrame)
    if avatarView.frame != avatarTarget { avatarView.frame = avatarTarget }
    if headerView.frame != bounds { headerView.frame = bounds }
    if let indicatorFrame = layout.replyIndicatorFrame, let replyIndicatorView, !replyIndicatorView.isHidden {
      let target = local(indicatorFrame)
      if replyIndicatorView.frame != target { replyIndicatorView.frame = target }
    }
    let textTarget = local(layout.textFrame)
    if textView.frame != textTarget { textView.frame = textTarget }
    if let embedLayout = layout.embedLayout {
      switch embedLayout {
      case .images(let images):
        let target = local(images.frame)
        if let imageGridView, imageGridView.frame != target { imageGridView.frame = target }
      case .external(let external):
        let target = local(external.frame)
        if let externalEmbedView, externalEmbedView.frame != target { externalEmbedView.frame = target }
      case .quote(let quote):
        let target = local(quote.frame)
        if let quoteCardView, quoteCardView.frame != target { quoteCardView.frame = target }
      case .recordWithMedia(let media, let quote):
        let mediaTarget = local(media.frame)
        if let imageGridView, imageGridView.frame != mediaTarget { imageGridView.frame = mediaTarget }
        let quoteTarget = local(quote.frame)
        if let quoteCardView, quoteCardView.frame != quoteTarget { quoteCardView.frame = quoteTarget }
      case .video(let videoFrame):
        let target = local(videoFrame)
        if let videoEmbedView, videoEmbedView.frame != target { videoEmbedView.frame = target }
      case .recordWithVideo(let videoFrame, let quote):
        let videoTarget = local(videoFrame)
        if let videoEmbedView, videoEmbedView.frame != videoTarget { videoEmbedView.frame = videoTarget }
        let quoteTarget = local(quote.frame)
        if let quoteCardView, quoteCardView.frame != quoteTarget { quoteCardView.frame = quoteTarget }
      case .recordWithExternal(let external, let quote):
        let extTarget = local(external.frame)
        if let externalEmbedView, externalEmbedView.frame != extTarget { externalEmbedView.frame = extTarget }
        let quoteTarget = local(quote.frame)
        if let quoteCardView, quoteCardView.frame != quoteTarget { quoteCardView.frame = quoteTarget }
      case .galleryCarousel(let galleryFrame):
        let target = local(galleryFrame)
        if let galleryCarouselView, galleryCarouselView.frame != target { galleryCarouselView.frame = target }
      case .recordWithGallery(let galleryFrame, let quote):
        let galleryTarget = local(galleryFrame)
        if let galleryCarouselView, galleryCarouselView.frame != galleryTarget {
          galleryCarouselView.frame = galleryTarget
        }
        let quoteTarget = local(quote.frame)
        if let quoteCardView, quoteCardView.frame != quoteTarget { quoteCardView.frame = quoteTarget }
      }
    }
    let actionBarTarget = local(layout.actionBarFrame)
    if actionBar.frame != actionBarTarget { actionBar.frame = actionBarTarget }
    let glyph = local(layout.optionsButtonFrame)
    if optionsGlyph.frame != glyph { optionsGlyph.frame = glyph }
    let buttonHeight = max(glyph.height, optionsButtonIntrinsicHeight)
    let buttonTarget = glyph.insetBy(dx: 0, dy: (glyph.height - buttonHeight) / 2)
    if optionsButton.frame != buttonTarget { optionsButton.frame = buttonTarget }
  }

  /// Whether a tap at `point` (in this view's local coordinates) opens the parent post.
  func tapOpensPost(at point: CGPoint) -> Bool {
    guard let hit = hitTest(point, with: nil) else { return false }
    if hit.isDescendant(of: avatarView) { return false }
    if let replyIndicatorView, !replyIndicatorView.isHidden, hit.isDescendant(of: replyIndicatorView) { return false }
    if let imageGridView, !imageGridView.isHidden, hit.isDescendant(of: imageGridView) { return false }
    if let externalEmbedView, !externalEmbedView.isHidden, hit.isDescendant(of: externalEmbedView) { return false }
    if let quoteCardView, !quoteCardView.isHidden, hit.isDescendant(of: quoteCardView) { return false }
    if let videoEmbedView, !videoEmbedView.isHidden, hit.isDescendant(of: videoEmbedView) { return false }
    if let galleryCarouselView, !galleryCarouselView.isHidden, hit.isDescendant(of: galleryCarouselView) { return false }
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
    largerAltTextBadges: Bool,
    autoplayVideos: Bool
  ) -> (hasImageGrid: Bool, hasExternalEmbed: Bool, hasQuoteCard: Bool, hasVideoEmbed: Bool, hasGalleryCarousel: Bool) {
    func local(_ rect: CGRect) -> CGRect {
      rect.offsetBy(dx: -origin.x, dy: -origin.y)
    }

    switch (embed, layout) {
    case (.images(let imgContent)?, .images(let imgLayout)?):
      hideExternalEmbedIfNeeded()
      hideQuoteCardIfNeeded()
      hideVideoEmbedIfNeeded()
      hideGalleryCarouselIfNeeded()
      let grid = ensureImageGridView()
      currentPrimaryImages = imgContent.images
      let target = local(imgLayout.frame)
      if grid.frame != target { grid.frame = target }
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
      let target = local(extLayout.frame)
      if card.frame != target { card.frame = target }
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
      let target = local(quoteLayout.frame)
      if card.frame != target { card.frame = target }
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
      let mediaTarget = local(mediaLayout.frame)
      if grid.frame != mediaTarget { grid.frame = mediaTarget }
      grid.configure(
        images: mediaContent.images, layout: mediaLayout, typography: typography,
        colors: colors, largerAltTextBadges: largerAltTextBadges)
      grid.onSelectImage = primaryImageSelectHandler
      grid.onShowAltText = altTextHandler
      if grid.isHidden { grid.isHidden = false }

      let card = ensureQuoteCardView()
      let quoteTarget = local(quoteLayout.frame)
      if card.frame != quoteTarget { card.frame = quoteTarget }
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
      let target = local(videoFrame)
      if videoView.frame != target { videoView.frame = target }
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
      let videoTarget = local(videoFrame)
      if videoView.frame != videoTarget { videoView.frame = videoTarget }
      videoView.configure(
        videoContent, targetSize: videoFrame.size, typography: typography,
        colors: colors, autoplayVideos: autoplayVideos, largerAltTextBadges: largerAltTextBadges)
      videoView.onOpenFullscreenVideo = primaryFullscreenVideoHandler
      if videoView.isHidden { videoView.isHidden = false }

      let card = ensureQuoteCardView()
      let quoteTarget = local(quoteLayout.frame)
      if card.frame != quoteTarget { card.frame = quoteTarget }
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
      let extTarget = local(extLayout.frame)
      if extCard.frame != extTarget { extCard.frame = extTarget }
      extCard.configure(extContent, layout: extLayout, typography: typography, colors: colors)
      extCard.onOpenLink = externalLinkHandler
      extCard.linkPreviewBrowser = actions?.linkPreviewBrowser
      if extCard.isHidden { extCard.isHidden = false }

      let card = ensureQuoteCardView()
      let quoteTarget = local(quoteLayout.frame)
      if card.frame != quoteTarget { card.frame = quoteTarget }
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
      let target = local(galleryFrame)
      if carousel.frame != target { carousel.frame = target }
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
      let galleryTarget = local(galleryFrame)
      if carousel.frame != galleryTarget { carousel.frame = galleryTarget }
      carousel.configure(
        images: galleryContent.images, height: galleryFrame.height,
        typography: typography, colors: colors)
      carousel.onSelectImage = primaryGallerySelectHandler
      if carousel.isHidden { carousel.isHidden = false }

      let card = ensureQuoteCardView()
      let quoteTarget = local(quoteLayout.frame)
      if card.frame != quoteTarget { card.frame = quoteTarget }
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

  private func ensureVideoEmbedView() -> FeedPostVideoEmbedView {
    if let videoEmbedView { return videoEmbedView }
    let view = FeedPostVideoEmbedView()
    addSubview(view)
    videoEmbedView = view
    return view
  }

  private func ensureGalleryCarouselView() -> FeedPostGalleryCarouselView {
    if let galleryCarouselView { return galleryCarouselView }
    let view = FeedPostGalleryCarouselView()
    addSubview(view)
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
