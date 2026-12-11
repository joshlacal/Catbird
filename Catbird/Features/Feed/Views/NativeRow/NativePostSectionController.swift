#if os(iOS)
import AVFoundation
import Petrel
import Synchronization
import UIKit

// MARK: - Native Post Section Content

/// Shared view-model adapter over `NativeFeedRowContent` (main post) and
/// `NativeFeedRowContent.ParentPostContent` (parent post in a 2-post reply row),
/// retaining `NativeFeedRowPostBox` by reference to avoid copying `AppBskyFeedDefs.PostView`.
struct NativePostSectionContent {
  let postBox: NativeFeedRowPostBox
  var post: AppBskyFeedDefs.PostView { postBox.post }
  let postID: String?
  let hasAppliedShadow: Bool
  let text: NSAttributedString
  let displayName: String
  let handle: String
  let timeText: String
  let timeAccessibilityLabel: String
  let verification: VerificationBadgeKind?
  let isAutomated: Bool
  let pronouns: String?
  let replyIndicator: NativeFeedRowReplyIndicatorContent?
  let actionBarState: FeedActionBarState
  let actionBarCounts: FeedActionBarCounts?
  let avatarURL: URL?
  let embed: NativeFeedRowEmbedContent?
  let presentation: NativeFeedRowContent.Presentation?
  let metadataColor: UIColor
  let cardColors: NativeFeedRowCardColors
  let largerAltTextBadges: Bool
  let autoplayVideos: Bool

  init(rowContent content: NativeFeedRowContent) {
    self.postBox = content.postBox
    self.postID = content.postID
    self.hasAppliedShadow = content.hasAppliedShadow
    self.text = content.text
    self.displayName = content.displayName
    self.handle = content.handle
    self.timeText = content.timeText
    self.timeAccessibilityLabel = content.timeAccessibilityLabel
    self.verification = content.verification
    self.isAutomated = content.isAutomated
    self.pronouns = content.pronouns
    self.replyIndicator = content.replyIndicator
    self.actionBarState = content.actionBarState
    self.actionBarCounts = content.actionBarCounts
    self.avatarURL = content.avatarURL
    self.embed = content.embed
    self.presentation = content.presentation
    self.metadataColor = content.metadataColor
    self.cardColors = content.cardColors
    self.largerAltTextBadges = content.largerAltTextBadges
    self.autoplayVideos = content.autoplayVideos
  }

  init(
    parentContent content: NativeFeedRowContent.ParentPostContent,
    postID: String?,
    metadataColor: UIColor,
    cardColors: NativeFeedRowCardColors,
    largerAltTextBadges: Bool,
    autoplayVideos: Bool
  ) {
    self.postBox = content.postBox
    self.postID = postID
    self.hasAppliedShadow = content.hasAppliedShadow
    self.text = content.text
    self.displayName = content.displayName
    self.handle = content.handle
    self.timeText = content.timeText
    self.timeAccessibilityLabel = content.timeAccessibilityLabel
    self.verification = content.verification
    self.isAutomated = content.isAutomated
    self.pronouns = content.pronouns
    self.replyIndicator = content.replyIndicator
    self.actionBarState = content.actionBarState
    self.actionBarCounts = content.actionBarCounts
    self.avatarURL = content.avatarURL
    self.embed = content.embed
    self.presentation = content.presentation
    self.metadataColor = metadataColor
    self.cardColors = cardColors
    self.largerAltTextBadges = largerAltTextBadges
    self.autoplayVideos = autoplayVideos
  }
}

// MARK: - Native Post Section Controller

/// Shared post-section rendering controller for `NativeFeedPostCell` (main post) and
/// `FeedPostParentSectionView` (parent post in a 2-post reply row).
///
/// Owns the 6 eager subviews (`avatarView`, `headerView`, `textView`, `actionBar`,
/// `optionsButton`, `optionsGlyph`) and 6 lazily allocated optional subviews
/// (`replyIndicatorView`, `imageGridView`, `externalEmbedView`, `quoteCardView`,
/// `videoEmbedView`, `galleryCarouselView`), mounting them directly into the caller's
/// `hostView` with a configurable coordinate origin offset so plain posts add zero wrapper
/// views or layers.
@MainActor
final class NativePostSectionController {
  /// The post text's accessibility identifier; only native rows have it.
  static let textAccessibilityIdentifier = "feedRow.native.text"

  struct AccessibilityShape: Equatable {
    let hasParent: Bool
    let hasRepost: Bool
    let hasReplyIndicator: Bool
    let hasImageGrid: Bool
    let hasExternalEmbed: Bool
    let hasQuoteCard: Bool
    let hasVideoEmbed: Bool
    let hasGalleryCarousel: Bool

    init(
      hasParent: Bool = false,
      hasRepost: Bool = false,
      hasReplyIndicator: Bool = false,
      hasImageGrid: Bool = false,
      hasExternalEmbed: Bool = false,
      hasQuoteCard: Bool = false,
      hasVideoEmbed: Bool = false,
      hasGalleryCarousel: Bool = false
    ) {
      self.hasParent = hasParent
      self.hasRepost = hasRepost
      self.hasReplyIndicator = hasReplyIndicator
      self.hasImageGrid = hasImageGrid
      self.hasExternalEmbed = hasExternalEmbed
      self.hasQuoteCard = hasQuoteCard
      self.hasVideoEmbed = hasVideoEmbed
      self.hasGalleryCarousel = hasGalleryCarousel
    }

    static let plain = AccessibilityShape()
  }

  private struct PostAccessibilityFlags: Equatable {
    let hasReplyIndicator: Bool
    let hasImageGrid: Bool
    let hasExternalEmbed: Bool
    let hasQuoteCard: Bool
    let hasVideoEmbed: Bool
    let hasGalleryCarousel: Bool

    static let plain = PostAccessibilityFlags(
      hasReplyIndicator: false,
      hasImageGrid: false,
      hasExternalEmbed: false,
      hasQuoteCard: false,
      hasVideoEmbed: false,
      hasGalleryCarousel: false)
  }

  // MARK: - Subviews

  let avatarView = FeedPostAvatarView()
  let headerView = FeedPostHeaderLineView()
  let textView = FeedPostTextView()
  let actionBar = FeedActionBarView.dequeueReusable()
  let optionsButton = PostOptionsMenuButtonView.dequeueReusable()
  let optionsGlyph = UIImageView(image: UIImage(systemName: "ellipsis"))

  private(set) var replyIndicatorView: FeedPostReplyIndicatorView?
  private(set) var imageGridView: FeedPostImageGridView?
  private(set) var externalEmbedView: FeedPostExternalEmbedView?
  private(set) var quoteCardView: FeedPostQuoteCardView?
  private(set) var videoEmbedView: FeedPostVideoEmbedView?
  private(set) var galleryCarouselView: FeedPostGalleryCarouselView?

  // MARK: - State

  private weak var hostView: UIView?
  private let isParent: Bool
  private let shadowObservation = NativePostShadowObservation()
  private var hasShadowObservation = false
  private var sectionLayout: FeedRowPostSectionLayout?
  private var coordinateOrigin: CGPoint = .zero
  private(set) var postBox: NativeFeedRowPostBox?
  var post: AppBskyFeedDefs.PostView? { postBox?.post }
  private(set) var currentPostID: String?
  private var currentPostURI: String?
  private var currentAuthorDID: String?
  private var currentReplyTargetDID: String?
  private var currentPrimaryImages: [AppBskyEmbedImages.ViewImage]?
  private var actions: NativeFeedRowActions?
  private var cachedActionBarActions: FeedActionBarActions?
  private var barState: FeedActionBarState?
  /// The post's counts measured ahead of display, kept for live count updates that leave a count
  /// unchanged.
  private var barCounts: FeedActionBarCounts?
  /// Whether the displayed `barState` currently reflects a modified `PostShadow`, so `willDisplay`
  /// skips `PostView` copies and `actionBar.apply` when no shadow exists.
  private(set) var hasAppliedShadow = false
  private var currentPostFlags = PostAccessibilityFlags.plain
  private var lastAccessibilityShape: AccessibilityShape? = .plain
  /// The options button's own height (`UIButton`'s intrinsic height); it does not change.
  private lazy var optionsButtonIntrinsicHeight = optionsButton.intrinsicContentSize.height

  // MARK: - Reusable Forwarding Closures

  /// Controller-owned reusable forwarding closures so `configure` allocates zero closures per dequeue.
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
      return handler(post, postID, self.isParent)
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

  // MARK: - Accessors

  var postURI: String? { currentPostURI ?? postBox?.post.uri.uriString() }
  var hasOptionsMenu: Bool { optionsButton.makeItems != nil }

  func matchesPostURI(_ uri: String) -> Bool {
    currentPostURI == uri
  }

  // MARK: - Initialization & Mounting

  init(isParent: Bool) {
    self.isParent = isParent
  }

  /// Mounts the 6 eager post subviews directly into `hostView` and configures shared VoiceOver
  /// actions and reading order.
  func mount(in hostView: UIView) {
    self.hostView = hostView
    for view in [avatarView, headerView, textView, actionBar, optionsGlyph, optionsButton] as [UIView] {
      hostView.addSubview(view)
    }
    optionsGlyph.contentMode = .center
    // The hosted row draws the glyph in the environment's font, the system body style.
    optionsGlyph.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .body)
    optionsGlyph.tintColor = .secondaryLabel
    optionsGlyph.isAccessibilityElement = false
    optionsButton.accessibilityLabel = String(
      localized: "Post Options", comment: "VoiceOver label for the post options menu button")
    textView.accessibilityIdentifier = Self.textAccessibilityIdentifier
    // The header spans the host view and positions its labels by the layout's frames;
    // it must not take touches meant for the avatar, text links or the row.
    headerView.isUserInteractionEnabled = false

    // Offered on the elements VoiceOver focuses (the text and the author's name) as well as on
    // the host view, which is a container and not itself an element.
    let openPostAction = UIAccessibilityCustomAction(
      name: String(localized: "Open post", comment: "VoiceOver custom action to open a post's thread")
    ) { [weak self] _ in
      self?.performOpenPost() ?? false
    }
    hostView.accessibilityCustomActions = [openPostAction]
    textView.rowAccessibilityActions = [openPostAction]
    headerView.nameAccessibilityActions = [openPostAction]
    // VoiceOver reads the row in the hosted row's order: the avatar, the header line, the options
    // button that ends it, the text, then the action bar.
    hostView.accessibilityElements = [avatarView, headerView, optionsButton, textView, actionBar]
    lastAccessibilityShape = .plain
  }

  // MARK: - Configuration

  /// Configures all post subviews for `content` using precomputed `layout` frames shifted by
  /// `origin` (`.zero` for root cells and `layout.postContainerFrame.origin` for nested parent
  /// sections). Returns the resolved `post.<uri>` accessibility identifier so the host can assign
  /// it to either itself or its lazy `postAccessibilityContainer`.
  @discardableResult
  func configure(
    _ content: NativePostSectionContent,
    layout: FeedRowPostSectionLayout,
    origin: CGPoint,
    typography: FeedRowTypography,
    displayScale: CGFloat,
    actions: NativeFeedRowActions,
    shadowUpdates: (@Sendable (String) async -> AsyncStream<AppBskyFeedDefs.PostView>)? = nil
  ) -> String {
    sectionLayout = layout
    coordinateOrigin = origin
    postBox = content.postBox
    currentPostID = content.postID
    hasAppliedShadow = content.hasAppliedShadow
    let uri = content.actionBarState.postURI
    currentPostURI = uri
    currentAuthorDID = content.presentation?.authorDID ?? content.post.author.did.didString()
    currentReplyTargetDID = content.replyIndicator?.targetDID
    currentPrimaryImages = nil
    self.actions = actions
    cachedActionBarActions = nil
    let postIdentifier = content.presentation?.contentAccessibilityIdentifier ?? "post.\(uri)"

    // Native rows only show posts whose avatar moderation does not conceal
    // (`NativeFeedRowSupport.classify`), so the author's avatar may be requested.
    let fallbackAvatarName = content.presentation?.avatarAccessibilityLabel == nil
      ? Self.avatarAccessibilityName(for: content.post.author)
      : ""
    avatarView.configure(
      url: content.avatarURL, pointSize: FeedRowMetrics.avatarSize,
      scale: displayScale, accessibilityName: fallbackAvatarName,
      precomputedAccessibilityLabel: content.presentation?.avatarAccessibilityLabel,
      precomputedRequest: content.presentation?.avatarRequest,
      precomputedScale: content.presentation?.avatarRequestScale ?? 0)
    avatarView.onTap = avatarTapHandler

    // `content.verification` already reflects the "hide verification badges" preference.
    headerView.configure(
      nameFrame: layout.nameFrame, badgeFrame: layout.badgeFrame,
      automationBadgeFrame: layout.automationBadgeFrame, pronounsFrame: layout.pronounsFrame,
      handleFrame: layout.handleFrame, timeFrame: layout.timeFrame, displayName: content.displayName,
      handle: content.handle, timeText: content.timeText,
      timeAccessibilityLabel: content.timeAccessibilityLabel, verification: content.verification,
      isAutomated: content.isAutomated, pronouns: content.pronouns, typography: typography,
      metadataColor: content.metadataColor, origin: origin, hideVerificationBadges: false,
      nameAttributedText: content.presentation?.nameAttributedText,
      handleAttributedText: content.presentation?.handleAttributedText,
      timeAttributedText: content.presentation?.timeAttributedText)

    if optionsGlyph.tintColor !== content.metadataColor {
      optionsGlyph.tintColor = content.metadataColor
    }

    let hasReplyIndicator: Bool
    if let indicator = content.replyIndicator, let indicatorFrame = layout.replyIndicatorFrame {
      let view = ensureReplyIndicatorView()
      let localFrame = local(indicatorFrame, origin: origin)
      if view.frame != localFrame { view.frame = localFrame }
      view.configure(indicator, typography: typography, metadataColor: content.metadataColor)
      view.onTap = replyIndicatorTapHandler
      if view.isHidden { view.isHidden = false }
      hasReplyIndicator = true
    } else {
      if let view = replyIndicatorView, !view.isHidden {
        view.prepareForReuse()
        view.isHidden = true
      }
      hasReplyIndicator = false
    }

    textView.attributedText = content.text
    textView.linePlacement = typography.bodyLine
    textView.onOpenLink = actions.openLink
    textView.linkPreviewBrowser = actions.linkPreviewBrowser

    // Optional native embeds (1–4 images, external link card, quote card, video/GIF,
    // gallery carousel, or recordWith* stacks).
    let embedFlags = configureEmbed(
      content.embed,
      layout: layout.embedLayout,
      origin: origin,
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

    currentPostFlags = PostAccessibilityFlags(
      hasReplyIndicator: hasReplyIndicator,
      hasImageGrid: embedFlags.hasImageGrid,
      hasExternalEmbed: embedFlags.hasExternalEmbed,
      hasQuoteCard: embedFlags.hasQuoteCard,
      hasVideoEmbed: embedFlags.hasVideoEmbed,
      hasGalleryCarousel: embedFlags.hasGalleryCarousel)

    // Live like/repost counts. When the coordinator drives shadow updates directly
    // (`shadowUpdates == nil`), zero Tasks, AsyncStreams, or Mutex acquisitions happen during
    // scrolling; tests or standalone hosts may still pass a per-cell stream.
    if let shadowUpdates {
      hasShadowObservation = true
      shadowObservation.replace(with: Task { [weak self] in
        for await merged in await shadowUpdates(uri) {
          guard !Task.isCancelled, let self, self.currentPostURI == uri, self.barState != nil else { return }
          self.applyShadowUpdate(merged: merged, hasShadow: true)
        }
      })
    } else if hasShadowObservation {
      hasShadowObservation = false
      shadowObservation.replace(with: nil)
    }

    return postIdentifier
  }

  // MARK: - Accessibility

  /// Rebuilds and attaches the post's VoiceOver `accessibilityElements` to `target` only when the
  /// active subview shape (including host chrome flags `hasParent` / `hasRepost`) changed since
  /// the last configuration or container reset. Returns `true` when elements were updated.
  @discardableResult
  func applyAccessibilityIfNeeded(
    to target: UIView,
    hasParent: Bool = false,
    hasRepost: Bool = false
  ) -> Bool {
    let shape = AccessibilityShape(
      hasParent: hasParent,
      hasRepost: hasRepost,
      hasReplyIndicator: currentPostFlags.hasReplyIndicator,
      hasImageGrid: currentPostFlags.hasImageGrid,
      hasExternalEmbed: currentPostFlags.hasExternalEmbed,
      hasQuoteCard: currentPostFlags.hasQuoteCard,
      hasVideoEmbed: currentPostFlags.hasVideoEmbed,
      hasGalleryCarousel: currentPostFlags.hasGalleryCarousel)
    guard shape != lastAccessibilityShape else { return false }
    lastAccessibilityShape = shape
    target.accessibilityElements = buildPostAccessibilityElements()
    return true
  }

  /// Clears the cached accessibility shape when the host tears down its external
  /// `postAccessibilityContainer` on reuse so the next container-hosted row rebuilds its elements.
  func resetAccessibilityShape() {
    lastAccessibilityShape = nil
  }

  func buildPostAccessibilityElements() -> [UIView] {
    var postElements: [UIView] = [avatarView, headerView, optionsButton]
    if currentPostFlags.hasReplyIndicator, let replyIndicatorView { postElements.append(replyIndicatorView) }
    postElements.append(textView)
    if currentPostFlags.hasImageGrid, let imageGridView { postElements.append(imageGridView) }
    if currentPostFlags.hasGalleryCarousel, let galleryCarouselView { postElements.append(galleryCarouselView) }
    if currentPostFlags.hasExternalEmbed, let externalEmbedView { postElements.append(externalEmbedView) }
    if currentPostFlags.hasVideoEmbed, let videoEmbedView { postElements.append(videoEmbedView) }
    if currentPostFlags.hasQuoteCard, let quoteCardView { postElements.append(quoteCardView) }
    postElements.append(actionBar)
    return postElements
  }

  // MARK: - Shadow Updates

  /// Applies a live optimistic shadow update directly to the action bar without spawning per-cell
  /// async streams or relayouting the row.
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

  // MARK: - Viewport Lifecycle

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

  // MARK: - Reuse & Clearing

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
    if let hostView, hostView.accessibilityIdentifier != nil {
      hostView.accessibilityIdentifier = nil
    }
    currentPostFlags = .plain
    postBox = nil
    currentPostID = nil
    currentPostURI = nil
    currentAuthorDID = nil
    currentReplyTargetDID = nil
    currentPrimaryImages = nil
    sectionLayout = nil
    coordinateOrigin = .zero
    actions = nil
    barState = nil
    barCounts = nil
    hasAppliedShadow = false
  }

  /// Removes the previous post's text and media from a reused section that cannot be configured,
  /// so it never shows a post it no longer belongs to.
  func clearContent() {
    textView.attributedText = nil
    avatarView.prepareForReuse()
    imageGridView?.clearImages()
    externalEmbedView?.clearImages()
    quoteCardView?.clearImages()
    videoEmbedView?.clearImages()
    galleryCarouselView?.clearImages()
  }

  // MARK: - Layout

  func layoutSubviews() {
    guard let hostView, let layout = sectionLayout else { return }
    let origin = coordinateOrigin

    let avatarTarget = local(layout.avatarFrame, origin: origin)
    if avatarView.frame != avatarTarget { avatarView.frame = avatarTarget }
    if headerView.frame != hostView.bounds { headerView.frame = hostView.bounds }
    if let indicatorFrame = layout.replyIndicatorFrame, let replyIndicatorView, !replyIndicatorView.isHidden {
      let target = local(indicatorFrame, origin: origin)
      if replyIndicatorView.frame != target { replyIndicatorView.frame = target }
    }
    let textTarget = local(layout.textFrame, origin: origin)
    if textView.frame != textTarget { textView.frame = textTarget }
    if let embedLayout = layout.embedLayout {
      switch embedLayout {
      case .images(let images):
        let target = local(images.frame, origin: origin)
        if let imageGridView, imageGridView.frame != target { imageGridView.frame = target }
      case .external(let external):
        let target = local(external.frame, origin: origin)
        if let externalEmbedView, externalEmbedView.frame != target { externalEmbedView.frame = target }
      case .quote(let quote):
        let target = local(quote.frame, origin: origin)
        if let quoteCardView, quoteCardView.frame != target { quoteCardView.frame = target }
      case .recordWithMedia(let media, let quote):
        let mediaTarget = local(media.frame, origin: origin)
        if let imageGridView, imageGridView.frame != mediaTarget { imageGridView.frame = mediaTarget }
        let quoteTarget = local(quote.frame, origin: origin)
        if let quoteCardView, quoteCardView.frame != quoteTarget { quoteCardView.frame = quoteTarget }
      case .video(let videoFrame):
        let target = local(videoFrame, origin: origin)
        if let videoEmbedView, videoEmbedView.frame != target { videoEmbedView.frame = target }
      case .recordWithVideo(let videoFrame, let quote):
        let videoTarget = local(videoFrame, origin: origin)
        if let videoEmbedView, videoEmbedView.frame != videoTarget { videoEmbedView.frame = videoTarget }
        let quoteTarget = local(quote.frame, origin: origin)
        if let quoteCardView, quoteCardView.frame != quoteTarget { quoteCardView.frame = quoteTarget }
      case .recordWithExternal(let external, let quote):
        let extTarget = local(external.frame, origin: origin)
        if let externalEmbedView, externalEmbedView.frame != extTarget { externalEmbedView.frame = extTarget }
        let quoteTarget = local(quote.frame, origin: origin)
        if let quoteCardView, quoteCardView.frame != quoteTarget { quoteCardView.frame = quoteTarget }
      case .galleryCarousel(let galleryFrame):
        let target = local(galleryFrame, origin: origin)
        if let galleryCarouselView, galleryCarouselView.frame != target { galleryCarouselView.frame = target }
      case .recordWithGallery(let galleryFrame, let quote):
        let galleryTarget = local(galleryFrame, origin: origin)
        if let galleryCarouselView, galleryCarouselView.frame != galleryTarget {
          galleryCarouselView.frame = galleryTarget
        }
        let quoteTarget = local(quote.frame, origin: origin)
        if let quoteCardView, quoteCardView.frame != quoteTarget { quoteCardView.frame = quoteTarget }
      }
    }
    let actionBarTarget = local(layout.actionBarFrame, origin: origin)
    if actionBar.frame != actionBarTarget { actionBar.frame = actionBarTarget }
    let glyph = local(layout.optionsButtonFrame, origin: origin)
    if optionsGlyph.frame != glyph { optionsGlyph.frame = glyph }
    // The hosted row overlays the padded glyph with this button, which SwiftUI sizes to the glyph's
    // width and the button's intrinsic height: the touch area reaches a few points above and below.
    let buttonHeight = max(glyph.height, optionsButtonIntrinsicHeight)
    let buttonTarget = glyph.insetBy(dx: 0, dy: (glyph.height - buttonHeight) / 2)
    if optionsButton.frame != buttonTarget { optionsButton.frame = buttonTarget }
  }

  // MARK: - Hit-Testing

  /// Whether a tap at `point` (in `hostView` coordinates) opens the post.
  /// - Parameters:
  ///   - point: Tap location in `hostView` coordinates.
  ///   - excludedView: Optional host-owned interactive view (such as `repostBannerView`) whose
  ///     descendants handle their own taps instead of opening the post.
  func tapOpensPost(at point: CGPoint, excluding excludedView: UIView? = nil) -> Bool {
    guard let hostView, let hit = hostView.hitTest(point, with: nil) else { return false }
    if hit.isDescendant(of: avatarView) { return false }
    if let excludedView, !excludedView.isHidden, hit.isDescendant(of: excludedView) { return false }
    if let replyIndicatorView, !replyIndicatorView.isHidden, hit.isDescendant(of: replyIndicatorView) { return false }
    if let imageGridView, !imageGridView.isHidden, hit.isDescendant(of: imageGridView) { return false }
    if let externalEmbedView, !externalEmbedView.isHidden, hit.isDescendant(of: externalEmbedView) { return false }
    if let quoteCardView, !quoteCardView.isHidden, hit.isDescendant(of: quoteCardView) { return false }
    if let videoEmbedView, !videoEmbedView.isHidden, hit.isDescendant(of: videoEmbedView) { return false }
    if let galleryCarouselView, !galleryCarouselView.isHidden, hit.isDescendant(of: galleryCarouselView) { return false }
    var view: UIView? = hit
    while let current = view, current !== hostView {
      if current is UIControl { return false }
      view = current.superview
    }
    if hit.isDescendant(of: textView) {
      return textView.link(at: hostView.convert(point, to: textView)) == nil
    }
    return true
  }

  // MARK: - Embed Configuration

  private func configureEmbed(
    _ embed: NativeFeedRowEmbedContent?,
    layout: FeedRowEmbedLayout?,
    origin: CGPoint,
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
      let target = local(imgLayout.frame, origin: origin)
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
      let target = local(extLayout.frame, origin: origin)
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
      let target = local(quoteLayout.frame, origin: origin)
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
      let mediaTarget = local(mediaLayout.frame, origin: origin)
      if grid.frame != mediaTarget { grid.frame = mediaTarget }
      grid.configure(
        images: mediaContent.images, layout: mediaLayout, typography: typography,
        colors: colors, largerAltTextBadges: largerAltTextBadges)
      grid.onSelectImage = primaryImageSelectHandler
      grid.onShowAltText = altTextHandler
      if grid.isHidden { grid.isHidden = false }

      let card = ensureQuoteCardView()
      let quoteTarget = local(quoteLayout.frame, origin: origin)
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
      let target = local(videoFrame, origin: origin)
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
      let videoTarget = local(videoFrame, origin: origin)
      if videoView.frame != videoTarget { videoView.frame = videoTarget }
      videoView.configure(
        videoContent, targetSize: videoFrame.size, typography: typography,
        colors: colors, autoplayVideos: autoplayVideos, largerAltTextBadges: largerAltTextBadges)
      videoView.onOpenFullscreenVideo = primaryFullscreenVideoHandler
      if videoView.isHidden { videoView.isHidden = false }

      let card = ensureQuoteCardView()
      let quoteTarget = local(quoteLayout.frame, origin: origin)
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
      let extTarget = local(extLayout.frame, origin: origin)
      if extCard.frame != extTarget { extCard.frame = extTarget }
      extCard.configure(extContent, layout: extLayout, typography: typography, colors: colors)
      extCard.onOpenLink = externalLinkHandler
      extCard.linkPreviewBrowser = actions?.linkPreviewBrowser
      if extCard.isHidden { extCard.isHidden = false }

      let card = ensureQuoteCardView()
      let quoteTarget = local(quoteLayout.frame, origin: origin)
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
      let target = local(galleryFrame, origin: origin)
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
      let galleryTarget = local(galleryFrame, origin: origin)
      if carousel.frame != galleryTarget { carousel.frame = galleryTarget }
      carousel.configure(
        images: galleryContent.images, height: galleryFrame.height,
        typography: typography, colors: colors)
      carousel.onSelectImage = primaryGallerySelectHandler
      if carousel.isHidden { carousel.isHidden = false }

      let card = ensureQuoteCardView()
      let quoteTarget = local(quoteLayout.frame, origin: origin)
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

  // MARK: - Lazy Subview Allocation & Hiding

  private func ensureReplyIndicatorView() -> FeedPostReplyIndicatorView {
    if let replyIndicatorView { return replyIndicatorView }
    let view = FeedPostReplyIndicatorView()
    hostView?.insertSubview(view, belowSubview: textView)
    replyIndicatorView = view
    return view
  }

  private func ensureImageGridView() -> FeedPostImageGridView {
    if let imageGridView { return imageGridView }
    let view = FeedPostImageGridView()
    hostView?.addSubview(view)
    imageGridView = view
    return view
  }

  private func ensureExternalEmbedView() -> FeedPostExternalEmbedView {
    if let externalEmbedView { return externalEmbedView }
    let view = FeedPostExternalEmbedView()
    hostView?.addSubview(view)
    externalEmbedView = view
    return view
  }

  private func ensureQuoteCardView() -> FeedPostQuoteCardView {
    if let quoteCardView { return quoteCardView }
    let view = FeedPostQuoteCardView()
    hostView?.addSubview(view)
    quoteCardView = view
    return view
  }

  private func ensureVideoEmbedView() -> FeedPostVideoEmbedView {
    if let videoEmbedView { return videoEmbedView }
    let view = FeedPostVideoEmbedView()
    hostView?.addSubview(view)
    videoEmbedView = view
    return view
  }

  private func ensureGalleryCarouselView() -> FeedPostGalleryCarouselView {
    if let galleryCarouselView { return galleryCarouselView }
    let view = FeedPostGalleryCarouselView()
    hostView?.addSubview(view)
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

  // MARK: - Helpers

  private func local(_ rect: CGRect, origin: CGPoint) -> CGRect {
    origin == .zero ? rect : rect.offsetBy(dx: -origin.x, dy: -origin.y)
  }

  private func performOpenPost() -> Bool {
    guard let post, let actions else { return false }
    actions.openPost(post)
    return true
  }

  /// The name VoiceOver reads for the avatar, as `AuthorAvatarColumn` builds it: the display
  /// name, or "@handle" when there is none.
  private static func avatarAccessibilityName(for author: AppBskyActorDefs.ProfileViewBasic) -> String {
    if let displayName = author.displayName, !displayName.isEmpty { return displayName }
    return "@\(author.handle.description)"
  }
}

// MARK: - Shadow Observation

/// Owns the task that applies a post's live counts. A separate `Sendable` object so the task is
/// also cancelled when the owning cell or section is deallocated: `deinit` is not isolated to the
/// main actor and cannot read `@MainActor` state.
final class NativePostShadowObservation: Sendable {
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
