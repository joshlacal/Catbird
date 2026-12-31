#if os(iOS)
  import AVFoundation
  import Petrel
  import UIKit

  // MARK: - Native Post Section Controller

  /// Shared post-section rendering controller for `NativeFeedPostCell` (main post) and
  /// `FeedPostParentSectionView` (a post above it in a reply or thread row).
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
      // periphery:ignore - compared by synthesized equality when updating VoiceOver order.
      let hasParent: Bool
      // periphery:ignore - compared by synthesized equality when updating VoiceOver order.
      let hasRepost: Bool
      // periphery:ignore - compared by synthesized equality when updating VoiceOver order.
      let hasKnownLikers: Bool
      // periphery:ignore - compared by synthesized equality when updating VoiceOver order.
      let post: PostAccessibilityFlags

      static let plain = AccessibilityShape(
        hasParent: false, hasRepost: false, hasKnownLikers: false, post: .plain
      )
    }

    struct PostAccessibilityFlags: Equatable {
      let hasReplyIndicator: Bool
      let hasLanguageLine: Bool
      let hasImageGrid: Bool
      let hasExternalEmbed: Bool
      let hasQuoteCard: Bool
      let hasVideoEmbed: Bool
      let hasGalleryCarousel: Bool
      /// The SwiftUI views the post shows.
      var leaves: Set<FeedRowLeafSlot> = []

      static let plain = PostAccessibilityFlags(
        hasReplyIndicator: false,
        hasLanguageLine: false,
        hasImageGrid: false,
        hasExternalEmbed: false,
        hasQuoteCard: false,
        hasVideoEmbed: false,
        hasGalleryCarousel: false
      )
    }

    // MARK: - Subviews

    let avatarView = FeedPostAvatarView()
    let headerView = FeedPostHeaderLineView()
    let textView = FeedPostTextView()
    let actionBar = FeedActionBarView.dequeueReusable()
    var knownLikersControl: FeedKnownLikersControl?
    // A dismantled SwiftUI button can retain its host's accessibility frame.
    // Native rows already reuse this button for the lifetime of the cell.
    let optionsButton = PostOptionsMenuButtonView()
    let optionsGlyph = UIImageView(image: UIImage(systemName: "ellipsis"))

    var replyIndicatorView: FeedPostReplyIndicatorView?
    var languageLineView: FeedPostLanguageLineView?
    var imageGridView: FeedPostImageGridView?
    var externalEmbedView: FeedPostExternalEmbedView?
    var quoteCardView: FeedPostQuoteCardView?
    var videoEmbedView: FeedPostVideoEmbedView?
    var galleryCarouselView: FeedPostGalleryCarouselView?
    var leafViews: [FeedRowLeafSlot: FeedRowLeafView] = [:]
    var readingTimeLabel: UILabel?

    // MARK: - State

    weak var hostView: UIView?
    /// Which post of the row this draws.
    var section: FeedRowSection
    let shadowObservation = NativePostShadowObservation()
    var hasShadowObservation = false
    var sectionLayout: FeedRowPostSectionLayout?
    var coordinateOrigin: CGPoint = .zero
    var postBox: NativeFeedRowPostBox?
    var post: AppBskyFeedDefs.PostView? { postBox?.post }
    var currentPostID: String?
    var currentPostURI: String?
    var currentAuthorDID: String?
    var currentReplyTargetDID: String?
    var currentPrimaryImages: [AppBskyEmbedImages.ViewImage]?
    var actions: NativeFeedRowActions?
    var cachedActionBarActions: FeedActionBarActions?
    var barState: FeedActionBarState?
    /// The post's counts measured ahead of display, kept for live count updates that leave a count
    /// unchanged.
    var barCounts: FeedActionBarCounts?
    /// Whether the displayed `barState` currently reflects a modified `PostShadow`, so `willDisplay`
    /// skips `PostView` copies and `actionBar.apply` when no shadow exists.
    var hasAppliedShadow = false
    var currentPostFlags = PostAccessibilityFlags.plain
    var lastAccessibilityShape: AccessibilityShape? = .plain
    /// The options button's own height (`UIButton`'s intrinsic height); it does not change.
    lazy var optionsButtonIntrinsicHeight = optionsButton.intrinsicContentSize.height

    // MARK: - Reusable Forwarding Closures

    /// Controller-owned reusable forwarding closures so `configure` allocates zero closures per dequeue.
    lazy var avatarTapHandler: () -> Void = { [weak self] in
      guard let self, let did = self.currentAuthorDID, let actions = self.actions else { return }
      actions.openProfile(did)
    }
    lazy var replyIndicatorTapHandler: () -> Void = { [weak self] in
      guard let self, let did = self.currentReplyTargetDID, let actions = self.actions else { return }
      actions.openProfile(did)
    }
    lazy var translateHandler: () -> Void = { [weak self] in
      guard let self, let postID = self.currentPostID else { return }
      self.actions?.translateForRow?(postID, self.section)
    }
    lazy var externalPlayHandler: () -> Void = { [weak self] in
      guard let self, let postID = self.currentPostID else { return }
      self.actions?.playExternalForRow?(postID, self.section)
    }
    lazy var linkedGifFailedHandler: () -> Void = { [weak self] in
      guard let self, let postID = self.currentPostID else { return }
      self.actions?.linkedGifFailedForRow?(postID, self.section)
    }
    lazy var primaryImageSelectHandler: (Int) -> Void = { [weak self] index in
      guard let self, let images = self.currentPrimaryImages, let actions = self.actions else { return }
      let zoomSource = self.imageGridView?.makeZoomSource(for: images)
      let placeholders = self.imageGridView?.displayedImagesByID() ?? [:]
      actions.presentImages(images, index: index, zoomSource: zoomSource, placeholderImages: placeholders)
    }
    lazy var primaryGallerySelectHandler: (Int) -> Void = { [weak self] index in
      guard let self, let images = self.currentPrimaryImages, let actions = self.actions else { return }
      let zoomSource = self.galleryCarouselView?.makeZoomSource(for: images)
      let placeholders = self.galleryCarouselView?.displayedImagesByID() ?? [:]
      actions.presentImages(images, index: index, zoomSource: zoomSource, placeholderImages: placeholders)
    }
    lazy var altTextHandler: (String) -> Void = { [weak self] altText in
      self?.actions?.showAltText(altText)
    }
    lazy var externalLinkHandler: (URL) -> Void = { [weak self] url in
      self?.actions?.openLink(url)
    }
    lazy var quoteOpenHandler: (ATProtocolURI) -> Void = { [weak self] uri in
      self?.actions?.openPostURI(uri)
    }
    lazy var staleQuoteTapHandler: (StaleQuoteState) -> Void = { [weak self] state in
      self?.actions?.openStaleQuote(state)
    }
    lazy var quoteImageSelectHandler:
      (
        [AppBskyEmbedImages.ViewImage], Int, NativeRowMediaZoomSource?, [String: UIImage]
      ) -> Void = { [weak self] images, index, zoomSource, placeholders in
        self?.actions?.presentImages(images, index: index, zoomSource: zoomSource, placeholderImages: placeholders)
      }
    lazy var primaryFullscreenVideoHandler: (AVPlayer, VideoModel) -> Void = { [weak self] player, model in
      guard let self, let actions = self.actions else { return }
      let zoomSource = self.videoEmbedView?.makeZoomSource(for: model.id)
      actions.presentFullscreenVideo(player: player, model: model, zoomSource: zoomSource)
    }
    lazy var quoteFullscreenVideoHandler:
      (
        AVPlayer, VideoModel, NativeRowMediaZoomSource?
      ) -> Void = { [weak self] player, model, zoomSource in
        self?.actions?.presentFullscreenVideo(player: player, model: model, zoomSource: zoomSource)
      }
    lazy var optionsMenuProvider: () -> [UIMenuElement] = { [weak self] in
      guard let self, let post = self.post, let actions = self.actions else { return [] }
      if let postID = self.currentPostID, let handler = actions.optionsMenuForRow {
        return handler(post, postID, self.section != .main)
      }
      return actions.optionsMenu(post)
    }
    lazy var forwardingActionBarActions = FeedActionBarActions(
      reply: { [weak self] in self?.resolvedActionBarActions()?.reply() },
      toggleRepost: { [weak self] in self?.resolvedActionBarActions()?.toggleRepost() },
      quote: { [weak self] in self?.resolvedActionBarActions()?.quote() },
      toggleLike: { [weak self] in self?.resolvedActionBarActions()?.toggleLike() },
      sendViaChat: { [weak self] in self?.resolvedActionBarActions()?.sendViaChat() },
      copyLink: { [weak self] in self?.resolvedActionBarActions()?.copyLink() },
      canShareImage: { [weak self] in self?.resolvedActionBarActions()?.canShareImage() == true },
      shareImage: { [weak self] in self?.resolvedActionBarActions()?.shareImage() },
      moreSharing: { [weak self] in self?.resolvedActionBarActions()?.moreSharing() }
    )

    // MARK: - Accessors & Initialization

    var postURI: String? { currentPostURI ?? postBox?.post.uri.uriString() }
    // periphery:ignore - verified by the native row tests.
    var leafIDsForTesting: [FeedRowLeafID] {
      FeedRowLeafSlot.allCases.compactMap { leafViews[$0]?.leafID }
    }
    var hasOptionsMenu: Bool { optionsButton.makeItems != nil }

    init(section: FeedRowSection) {
      self.section = section
    }

    func matchesPostURI(_ uri: String) -> Bool {
      currentPostURI == uri
    }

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
  }

  // MARK: - Mounting, Accessibility & Lifecycle

  extension NativePostSectionController {
    /// Mounts the 6 eager post subviews directly into `hostView` and configures shared VoiceOver
    /// actions and reading order.
    func mount(in hostView: UIView) {
      self.hostView = hostView
      for view in [avatarView, headerView, textView, actionBar, optionsGlyph, optionsButton] as [UIView] {
        hostView.addSubview(view)
      }
      optionsGlyph.contentMode = .center
      // The SwiftUI row draws the glyph in the environment's font, the system body style.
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
      // VoiceOver reads the row in the SwiftUI row's order: the avatar, the header line, the options
      // button that ends it, the text, then the action bar.
      hostView.accessibilityElements = [avatarView, headerView, optionsButton, textView, actionBar]
      lastAccessibilityShape = .plain
    }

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
        hasKnownLikers: knownLikersControl?.isHidden == false,
        post: currentPostFlags
      )
      guard shape != lastAccessibilityShape else { return false }
      lastAccessibilityShape = shape
      target.accessibilityElements = buildPostAccessibilityElements()
      return true
    }

    /// Clears the cached accessibility shape when the host tears down its external
    /// `postAccessibilityContainer` on reuse so the next row with a container rebuilds its elements.
    func resetAccessibilityShape() {
      lastAccessibilityShape = nil
    }

    func buildPostAccessibilityElements() -> [UIView] {
      func leaves(_ slots: FeedRowLeafSlot...) -> [UIView] {
        slots.filter(currentPostFlags.leaves.contains).compactMap { leafViews[$0] }
      }
      if currentPostFlags.leaves.contains(.post) { return leaves(.post) }
      if currentPostFlags.leaves.contains(.card) { return leaves(.banner) + [avatarView] + leaves(.card) }
      var postElements: [UIView] = leaves(.banner) + [avatarView, headerView]
      if let readingTimeLabel, !readingTimeLabel.isHidden { postElements.append(readingTimeLabel) }
      postElements.append(optionsButton)
      postElements += leaves(.topic)
      if currentPostFlags.hasReplyIndicator, let replyIndicatorView { postElements.append(replyIndicatorView) }
      postElements += leaves(.gate, .labels)
      if !textView.isHidden { postElements.append(textView) }
      if currentPostFlags.hasLanguageLine, let languageLineView { postElements.append(languageLineView) }
      if currentPostFlags.hasImageGrid, let imageGridView { postElements.append(imageGridView) }
      if currentPostFlags.hasGalleryCarousel, let galleryCarouselView { postElements.append(galleryCarouselView) }
      if currentPostFlags.hasExternalEmbed, let externalEmbedView { postElements.append(externalEmbedView) }
      if currentPostFlags.hasVideoEmbed, let videoEmbedView { postElements.append(videoEmbedView) }
      postElements += leaves(.embed)
      if currentPostFlags.hasQuoteCard, let quoteCardView { postElements.append(quoteCardView) }
      postElements.append(actionBar)
      if let knownLikersControl, !knownLikersControl.isHidden { postElements.append(knownLikersControl) }
      return postElements
    }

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

    func prepareForReuse() {
      if hasShadowObservation {
        hasShadowObservation = false
        shadowObservation.replace(with: nil)
      }
      avatarView.prepareForCellReuse()
      knownLikersControl?.clear()
      hideReplyIndicatorIfNeeded()
      hideLanguageLineIfNeeded()
      hideAllEmbedsIfNeeded()
      for view in leafViews.values where view.leafID != nil { view.clear() }
      textView.onOpenLink = nil
      textView.linkPreviewBrowser = nil
      actionBar.actions = nil
      cachedActionBarActions = nil
      optionsButton.makeItems = nil
      if let hostView, hostView.accessibilityIdentifier != nil {
        hostView.accessibilityIdentifier = nil
      }
      resetConfiguredState()
    }

    /// Removes the previous post's text and media from a reused section that cannot be configured,
    /// so it never shows a post it no longer belongs to.
    func clearContent() {
      textView.attributedText = nil
      avatarView.prepareForReuse()
      knownLikersControl?.clear()
      imageGridView?.clearImages()
      externalEmbedView?.clearImages()
      quoteCardView?.clearImages()
      videoEmbedView?.clearImages()
      galleryCarouselView?.clearImages()
      for view in leafViews.values { view.clear() }
    }

    private func resetConfiguredState() {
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

    private func performOpenPost() -> Bool {
      guard let post, let actions else { return false }
      actions.openPost(post)
      return true
    }
  }
#endif
