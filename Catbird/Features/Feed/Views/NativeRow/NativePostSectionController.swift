#if os(iOS)
import AVFoundation
import Petrel
import Synchronization
import UIKit

// MARK: - Native Post Section Content

/// Shared view-model adapter over `NativeFeedRowContent` and `NativeFeedRowContent.ParentPostContent`
/// consumed by `NativePostSectionController`.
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

  init(_ content: NativeFeedRowContent) {
    postBox = content.postBox
    postID = content.postID
    hasAppliedShadow = content.hasAppliedShadow
    text = content.text
    displayName = content.displayName
    handle = content.handle
    timeText = content.timeText
    timeAccessibilityLabel = content.timeAccessibilityLabel
    verification = content.verification
    isAutomated = content.isAutomated
    pronouns = content.pronouns
    replyIndicator = content.replyIndicator
    actionBarState = content.actionBarState
    actionBarCounts = content.actionBarCounts
    avatarURL = content.avatarURL
    embed = content.embed
    presentation = content.presentation
    metadataColor = content.metadataColor
    cardColors = content.cardColors
    largerAltTextBadges = content.largerAltTextBadges
    autoplayVideos = content.autoplayVideos
  }

  init(
    _ content: NativeFeedRowContent.ParentPostContent,
    postID: String?,
    metadataColor: UIColor,
    cardColors: NativeFeedRowCardColors,
    largerAltTextBadges: Bool,
    autoplayVideos: Bool
  ) {
    postBox = content.postBox
    self.postID = postID
    hasAppliedShadow = content.hasAppliedShadow
    text = content.text
    displayName = content.displayName
    handle = content.handle
    timeText = content.timeText
    timeAccessibilityLabel = content.timeAccessibilityLabel
    verification = content.verification
    isAutomated = content.isAutomated
    pronouns = content.pronouns
    replyIndicator = content.replyIndicator
    actionBarState = content.actionBarState
    actionBarCounts = content.actionBarCounts
    avatarURL = content.avatarURL
    embed = content.embed
    presentation = content.presentation
    self.metadataColor = metadataColor
    self.cardColors = cardColors
    self.largerAltTextBadges = largerAltTextBadges
    self.autoplayVideos = autoplayVideos
  }
}

extension FeedRowLayout {
  var postSectionLayout: FeedRowPostSectionLayout {
    FeedRowPostSectionLayout(
      postContainerFrame: postContainerFrame,
      avatarFrame: avatarFrame,
      nameFrame: nameFrame,
      badgeFrame: badgeFrame,
      automationBadgeFrame: automationBadgeFrame,
      pronounsFrame: pronounsFrame,
      handleFrame: handleFrame,
      timeFrame: timeFrame,
      optionsButtonFrame: optionsButtonFrame,
      replyIndicatorFrame: replyIndicatorFrame,
      textFrame: textFrame,
      embedLayout: embedLayout,
      actionBarFrame: actionBarFrame)
  }
}

// MARK: - Native Post Section Controller

/// Shared post-section rendering controller mounted directly into a host `UIView`
/// (`NativeFeedPostCell.contentView` for main posts, `FeedPostParentSectionView` for parent posts).
///
/// Owns all 6 eager post subviews and 6 lazily allocated optional subviews without introducing an
/// intermediate wrapper `UIView` or `CALayer`.
@MainActor
final class NativePostSectionController {
  /// Optional container configuration used by `NativeFeedPostCell` when a parent post or repost
  /// banner sits above the main post so VoiceOver observes the exact `post.<uri>` bounds.
  struct AccessibilityContainerConfig {
    let container: UIView
    let leadingElement: UIView
  }

  private struct AccessibilityShape: Equatable {
    let leadingElementID: ObjectIdentifier?
    let hasReplyIndicator: Bool
    let hasImageGrid: Bool
    let hasExternalEmbed: Bool
    let hasQuoteCard: Bool
    let hasVideoEmbed: Bool
    let hasGalleryCarousel: Bool
  }

  private struct EmbedFlags {
    let hasImageGrid: Bool
    let hasExternalEmbed: Bool
    let hasQuoteCard: Bool
    let hasVideoEmbed: Bool
    let hasGalleryCarousel: Bool
  }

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

  private let isParent: Bool
  private weak var hostView: UIView?
  private let shadowObservation = NativePostShadowObservation()
  private var hasShadowObservation = false
  private var sectionLayout: FeedRowPostSectionLayout?
  private var layoutOrigin: CGPoint = .zero
  private(set) var postBox: NativeFeedRowPostBox?
  var post: AppBskyFeedDefs.PostView? { postBox?.post }
  private(set) var currentPostID: String?
  private(set) var currentPostURI: String?
  private var currentAuthorDID: String?
  private var currentReplyTargetDID: String?
  private var currentPrimaryImages: [AppBskyEmbedImages.ViewImage]?
  private(set) var actions: NativeFeedRowActions?
  private var cachedActionBarActions: FeedActionBarActions?
  private var barState: FeedActionBarState?
  /// The post's counts measured ahead of display, kept for live count updates that leave a count
  /// unchanged.
  private var barCounts: FeedActionBarCounts?
  /// Whether the displayed `barState` currently reflects a modified `PostShadow`, so `willDisplay`
  /// skips `PostView` copies and `actionBar.apply` when no shadow exists.
  private(set) var hasAppliedShadow = false
  private var lastAccessibilityShape: AccessibilityShape?
  /// The options button's own height (`UIButton`'s intrinsic height); it does not change.
  private lazy var optionsButtonIntrinsicHeight = optionsButton.intrinsicContentSize.height

  /// Reusable forwarding closures so `configure` allocates zero closures per dequeue.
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
  private lazy var fullscreenVideoHandler: (AVPlayer, VideoModel) -> Void = { [weak self] player, model in
    self?.actions?.openFullscreenVideo(player, model)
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

  var postURI: String? { currentPostURI ?? postBox?.post.uri.uriString() }
  var hasOptionsMenu: Bool { optionsButton.makeItems != nil }

  init(isParent: Bool) {
    self.isParent = isParent
  }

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
    textView.accessibilityIdentifier = NativeFeedPostCell.textAccessibilityIdentifier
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
    lastAccessibilityShape = AccessibilityShape(
      leadingElementID: nil,
      hasReplyIndicator: false,
      hasImageGrid: false,
      hasExternalEmbed: false,
      hasQuoteCard: false,
      hasVideoEmbed: false,
      hasGalleryCarousel: false)
  }

  // MARK: - Configuration

  func configure(
    _ content: NativePostSectionContent,
    layout: FeedRowPostSectionLayout,
    origin: CGPoint,
    typography: FeedRowTypography,
    actions: NativeFeedRowActions,
    accessibilityContainer: AccessibilityContainerConfig? = nil,
    shadowUpdates: (@Sendable (String) async -> AsyncStream<AppBskyFeedDefs.PostView>)? = nil
  ) {
    sectionLayout = layout
    layoutOrigin = origin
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
    let displayScale = hostView?.traitCollection.displayScale ?? 1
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

    let activeReplyIndicator: FeedPostReplyIndicatorView?
    if let indicator = content.replyIndicator, let indicatorFrame = layout.replyIndicatorFrame {
      let view = ensureReplyIndicatorView()
      let localFrame = local(indicatorFrame, origin: origin)
      if view.frame != localFrame { view.frame = localFrame }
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

    // Update VoiceOver reading order. Only rebuild the bridged `accessibilityElements` array when
    // the active optional subview shape actually changes from the previous configuration.
    let leadingElementID: ObjectIdentifier? = if let accessibilityContainer {
      ObjectIdentifier(accessibilityContainer.leadingElement)
    } else {
      nil
    }
    let shape = AccessibilityShape(
      leadingElementID: leadingElementID,
      hasReplyIndicator: activeReplyIndicator != nil,
      hasImageGrid: embedFlags.hasImageGrid,
      hasExternalEmbed: embedFlags.hasExternalEmbed,
      hasQuoteCard: embedFlags.hasQuoteCard,
      hasVideoEmbed: embedFlags.hasVideoEmbed,
      hasGalleryCarousel: embedFlags.hasGalleryCarousel)
    let shapeChanged = shape != lastAccessibilityShape

    if let accessibilityContainer {
      accessibilityContainer.container.accessibilityIdentifier = postIdentifier
      if let hostView, hostView.accessibilityIdentifier != nil {
        hostView.accessibilityIdentifier = nil
      }
      if shapeChanged {
        accessibilityContainer.container.accessibilityElements = buildPostAccessibilityElements(
          replyIndicator: activeReplyIndicator, embedFlags: embedFlags)
        accessibilityContainer.container.accessibilityCustomActions = hostView?.accessibilityCustomActions
        hostView?.accessibilityElements = [
          accessibilityContainer.leadingElement,
          accessibilityContainer.container,
        ]
      }
    } else {
      hostView?.accessibilityIdentifier = postIdentifier
      if shapeChanged {
        hostView?.accessibilityElements = buildPostAccessibilityElements(
          replyIndicator: activeReplyIndicator, embedFlags: embedFlags)
      }
    }
    lastAccessibilityShape = shape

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
  }

  // MARK: - Shadow Updates & Viewport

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

  // MARK: - Layout

  func layoutSubviews() {
    guard let hostView, let layout = sectionLayout else { return }
    let origin = layoutOrigin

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
    lastAccessibilityShape = nil
    postBox = nil
    currentPostID = nil
    currentPostURI = nil
    currentAuthorDID = nil
    currentReplyTargetDID = nil
    currentPrimaryImages = nil
    sectionLayout = nil
    layoutOrigin = .zero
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

  // MARK: - Hit Testing

  /// Whether a tap at `point` (in `hostView` coordinates) opens this post.
  func tapOpensPost(at point: CGPoint, excluding excludedView: UIView? = nil) -> Bool {
    guard let hostView, let hit = hostView.hitTest(point, with: nil) else { return false }
    if let excludedView, !excludedView.isHidden, hit.isDescendant(of: excludedView) { return false }
    if hit.isDescendant(of: avatarView) { return false }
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

  // MARK: - Private Helpers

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

  private func performOpenPost() -> Bool {
    guard let post, let actions else { return false }
    actions.openPost(post)
    return true
  }

  private func local(_ rect: CGRect, origin: CGPoint) -> CGRect {
    origin == .zero ? rect : rect.offsetBy(dx: -origin.x, dy: -origin.y)
  }

  private func buildPostAccessibilityElements(
    replyIndicator: FeedPostReplyIndicatorView?,
    embedFlags: EmbedFlags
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
    origin: CGPoint,
    typography: FeedRowTypography,
    colors: NativeFeedRowCardColors,
    largerAltTextBadges: Bool,
    autoplayVideos: Bool
  ) -> EmbedFlags {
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
      return EmbedFlags(
        hasImageGrid: true, hasExternalEmbed: false, hasQuoteCard: false,
        hasVideoEmbed: false, hasGalleryCarousel: false)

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
      return EmbedFlags(
        hasImageGrid: false, hasExternalEmbed: true, hasQuoteCard: false,
        hasVideoEmbed: false, hasGalleryCarousel: false)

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
      card.onSelectQuotedImage = quoteImageSelectHandler
      card.onShowAltText = altTextHandler
      card.onOpenLink = externalLinkHandler
      card.onOpenFullscreenVideo = fullscreenVideoHandler
      card.linkPreviewBrowser = actions?.linkPreviewBrowser
      if card.isHidden { card.isHidden = false }
      return EmbedFlags(
        hasImageGrid: false, hasExternalEmbed: false, hasQuoteCard: true,
        hasVideoEmbed: false, hasGalleryCarousel: false)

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
      card.onSelectQuotedImage = quoteImageSelectHandler
      card.onShowAltText = altTextHandler
      card.onOpenLink = externalLinkHandler
      card.onOpenFullscreenVideo = fullscreenVideoHandler
      card.linkPreviewBrowser = actions?.linkPreviewBrowser
      if card.isHidden { card.isHidden = false }
      return EmbedFlags(
        hasImageGrid: true, hasExternalEmbed: false, hasQuoteCard: true,
        hasVideoEmbed: false, hasGalleryCarousel: false)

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
      videoView.onOpenFullscreenVideo = fullscreenVideoHandler
      if videoView.isHidden { videoView.isHidden = false }
      return EmbedFlags(
        hasImageGrid: false, hasExternalEmbed: false, hasQuoteCard: false,
        hasVideoEmbed: true, hasGalleryCarousel: false)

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
      videoView.onOpenFullscreenVideo = fullscreenVideoHandler
      if videoView.isHidden { videoView.isHidden = false }

      let card = ensureQuoteCardView()
      let quoteTarget = local(quoteLayout.frame, origin: origin)
      if card.frame != quoteTarget { card.frame = quoteTarget }
      card.configure(
        quoteContent, layout: quoteLayout, typography: typography,
        colors: colors, largerAltTextBadges: largerAltTextBadges, autoplayVideos: autoplayVideos)
      card.onOpenQuotedPost = quoteOpenHandler
      card.onSelectQuotedImage = quoteImageSelectHandler
      card.onShowAltText = altTextHandler
      card.onOpenLink = externalLinkHandler
      card.onOpenFullscreenVideo = fullscreenVideoHandler
      card.linkPreviewBrowser = actions?.linkPreviewBrowser
      if card.isHidden { card.isHidden = false }
      return EmbedFlags(
        hasImageGrid: false, hasExternalEmbed: false, hasQuoteCard: true,
        hasVideoEmbed: true, hasGalleryCarousel: false)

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
      card.onSelectQuotedImage = quoteImageSelectHandler
      card.onShowAltText = altTextHandler
      card.onOpenLink = externalLinkHandler
      card.onOpenFullscreenVideo = fullscreenVideoHandler
      card.linkPreviewBrowser = actions?.linkPreviewBrowser
      if card.isHidden { card.isHidden = false }
      return EmbedFlags(
        hasImageGrid: false, hasExternalEmbed: true, hasQuoteCard: true,
        hasVideoEmbed: false, hasGalleryCarousel: false)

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
      carousel.onSelectImage = primaryImageSelectHandler
      if carousel.isHidden { carousel.isHidden = false }
      return EmbedFlags(
        hasImageGrid: false, hasExternalEmbed: false, hasQuoteCard: false,
        hasVideoEmbed: false, hasGalleryCarousel: true)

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
      carousel.onSelectImage = primaryImageSelectHandler
      if carousel.isHidden { carousel.isHidden = false }

      let card = ensureQuoteCardView()
      let quoteTarget = local(quoteLayout.frame, origin: origin)
      if card.frame != quoteTarget { card.frame = quoteTarget }
      card.configure(
        quoteContent, layout: quoteLayout, typography: typography,
        colors: colors, largerAltTextBadges: largerAltTextBadges, autoplayVideos: autoplayVideos)
      card.onOpenQuotedPost = quoteOpenHandler
      card.onSelectQuotedImage = quoteImageSelectHandler
      card.onShowAltText = altTextHandler
      card.onOpenLink = externalLinkHandler
      card.onOpenFullscreenVideo = fullscreenVideoHandler
      card.linkPreviewBrowser = actions?.linkPreviewBrowser
      if card.isHidden { card.isHidden = false }
      return EmbedFlags(
        hasImageGrid: false, hasExternalEmbed: false, hasQuoteCard: true,
        hasVideoEmbed: false, hasGalleryCarousel: true)

    default:
      hideImageGridIfNeeded()
      hideExternalEmbedIfNeeded()
      hideQuoteCardIfNeeded()
      hideVideoEmbedIfNeeded()
      hideGalleryCarouselIfNeeded()
      return EmbedFlags(
        hasImageGrid: false, hasExternalEmbed: false, hasQuoteCard: false,
        hasVideoEmbed: false, hasGalleryCarousel: false)
    }
  }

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

  /// The name VoiceOver reads for the avatar, as `AuthorAvatarColumn` builds it: the display
  /// name, or "@handle" when there is none.
  private static func avatarAccessibilityName(for author: AppBskyActorDefs.ProfileViewBasic) -> String {
    if let displayName = author.displayName, !displayName.isEmpty { return displayName }
    return "@\(author.handle.description)"
  }
}

// MARK: - Shadow Observation

/// Owns the task that applies a post's live counts. A separate `Sendable` object so the task is
/// also cancelled when the owning view or cell is deallocated: `deinit` is not isolated to the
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
