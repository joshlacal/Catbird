#if os(iOS)
  import Petrel
  import UIKit

  // MARK: - Configuration, Layout & Hit-Testing

  extension NativePostSectionController {
    /// Configures all post subviews for `content` using precomputed `context.layout` frames shifted by
    /// `context.origin` (`.zero` for root cells and `layout.postContainerFrame.origin` for nested
    /// parent sections). Returns the resolved `post.<uri>` accessibility identifier so the host can
    /// assign it to either itself or its lazy `postAccessibilityContainer`.
    @discardableResult
    func configure(
      _ content: NativePostSectionContent,
      context: NativePostSectionConfigureContext
    ) -> String {
      sectionLayout = context.layout
      coordinateOrigin = context.origin
      postBox = content.postBox
      currentPostID = content.postID
      hasAppliedShadow = content.hasAppliedShadow
      let uri = content.actionBarState.postURI
      currentPostURI = uri
      currentAuthorDID = content.presentation?.authorDID ?? content.post.author.did.didString()
      currentReplyTargetDID = content.replyIndicator?.targetDID
      currentPrimaryImages = nil
      actions = context.actions
      cachedActionBarActions = nil
      let postIdentifier = content.presentation?.contentAccessibilityIdentifier ?? "post.\(uri)"

      configureAvatarAndHeader(content, context: context)
      let hasReplyIndicator = configureReplyIndicator(content, context: context)
      configureTextAndActions(content, context: context)
      let hasLanguageLine = configureLanguageLine(content, context: context)

      let embedFlags = configureEmbed(
        content.embed,
        layout: context.layout.embedLayout,
        content: content,
        context: context
      )
      currentPostFlags = PostAccessibilityFlags(
        hasReplyIndicator: hasReplyIndicator,
        hasLanguageLine: hasLanguageLine,
        hasImageGrid: embedFlags.hasImageGrid,
        hasExternalEmbed: embedFlags.hasExternalEmbed,
        hasQuoteCard: embedFlags.hasQuoteCard,
        hasVideoEmbed: embedFlags.hasVideoEmbed,
        hasGalleryCarousel: embedFlags.hasGalleryCarousel
      )

      configureShadowObservation(uri: uri, shadowUpdates: context.shadowUpdates)
      return postIdentifier
    }

    private func configureAvatarAndHeader(
      _ content: NativePostSectionContent,
      context: NativePostSectionConfigureContext
    ) {
      // Native rows only show posts whose avatar moderation does not conceal
      // (`NativeFeedRowSupport.classify`), so the author's avatar may be requested.
      let fallbackAvatarName =
        content.presentation?.avatarAccessibilityLabel == nil
        ? Self.avatarAccessibilityName(for: content.post.author)
        : ""
      avatarView.configure(
        url: content.avatarURL, pointSize: FeedRowMetrics.avatarSize,
        scale: context.displayScale, accessibilityName: fallbackAvatarName,
        identity: FeedPostAvatarView.Identity(
          did: currentAuthorDID, displayName: content.displayName, handle: content.handle,
          font: context.typography.name),
        precomputedAccessibilityLabel: content.presentation?.avatarAccessibilityLabel,
        precomputedRequest: content.presentation?.avatarRequest,
        precomputedScale: content.presentation?.avatarRequestScale ?? 0)
      avatarView.onTap = avatarTapHandler

      // `content.verification` already reflects the "hide verification badges" preference.
      let layout = context.layout
      headerView.configure(
        nameFrame: layout.nameFrame, badgeFrame: layout.badgeFrame,
        automationBadgeFrame: layout.automationBadgeFrame, pronounsFrame: layout.pronounsFrame,
        handleFrame: layout.handleFrame, timeFrame: layout.timeFrame, displayName: content.displayName,
        handle: content.handle, timeText: content.timeText,
        timeAccessibilityLabel: content.timeAccessibilityLabel, verification: content.verification,
        isAutomated: content.isAutomated, pronouns: content.pronouns, typography: context.typography,
        metadataColor: content.metadataColor, origin: context.origin, hideVerificationBadges: false,
        nameAttributedText: content.presentation?.nameAttributedText,
        handleAttributedText: content.presentation?.handleAttributedText,
        timeAttributedText: content.presentation?.timeAttributedText)

      if optionsGlyph.tintColor !== content.metadataColor {
        optionsGlyph.tintColor = content.metadataColor
      }
    }

    private func configureReplyIndicator(
      _ content: NativePostSectionContent,
      context: NativePostSectionConfigureContext
    ) -> Bool {
      guard let indicator = content.replyIndicator,
        let indicatorFrame = context.layout.replyIndicatorFrame
      else {
        hideReplyIndicatorIfNeeded()
        return false
      }
      let view = ensureReplyIndicatorView()
      setFrame(view, to: indicatorFrame, origin: context.origin)
      view.configure(indicator, typography: context.typography, metadataColor: content.metadataColor)
      view.onTap = replyIndicatorTapHandler
      if view.isHidden { view.isHidden = false }
      return true
    }

    private func configureLanguageLine(
      _ content: NativePostSectionContent,
      context: NativePostSectionConfigureContext
    ) -> Bool {
      guard let line = content.languageLine, let lineFrame = context.layout.languageLineFrame else {
        hideLanguageLineIfNeeded()
        return false
      }
      let view = ensureLanguageLineView()
      setFrame(view, to: lineFrame, origin: context.origin)
      view.configure(line, typography: context.typography)
      view.onTranslate = translateHandler
      if view.isHidden { view.isHidden = false }
      return true
    }

    private func configureTextAndActions(
      _ content: NativePostSectionContent,
      context: NativePostSectionConfigureContext
    ) {
      textView.attributedText = content.text
      textView.linePlacement = context.typography.bodyLine
      textView.onOpenLink = context.actions.openLink
      textView.linkPreviewBrowser = context.actions.linkPreviewBrowser

      if actionBar.actions == nil {
        actionBar.actions = forwardingActionBarActions
      }
      barState = content.actionBarState
      barCounts = content.actionBarCounts
      actionBar.apply(content.actionBarState, counts: content.actionBarCounts)
      if let likers = content.postBox.knownLikers, let hostView {
        let control = knownLikersControl ?? FeedKnownLikersControl(frame: .zero)
        if control.superview !== hostView { hostView.addSubview(control) }
        knownLikersControl = control
        control.configure(
          likers, context: context, metadataColor: content.metadataColor, uri: content.actionBarState.postURI)
      } else {
        knownLikersControl?.clear()
      }
      if !hasOptionsMenu {
        optionsButton.makeItems = optionsMenuProvider
      }
    }

    private func configureShadowObservation(
      uri: String,
      shadowUpdates: (@Sendable (String) async -> AsyncStream<AppBskyFeedDefs.PostView>)?
    ) {
      // Live like/repost counts. When the coordinator drives shadow updates directly
      // (`shadowUpdates == nil`), zero Tasks, AsyncStreams, or Mutex acquisitions happen during
      // scrolling; tests or standalone hosts may still pass a per-cell stream.
      if let shadowUpdates {
        hasShadowObservation = true
        shadowObservation.replace(
          with: Task { [weak self] in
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

    // MARK: - Layout

    func layoutSubviews() {
      guard let hostView, let layout = sectionLayout else { return }
      let origin = coordinateOrigin

      setFrame(avatarView, to: layout.avatarFrame, origin: origin)
      if headerView.frame != hostView.bounds { headerView.frame = hostView.bounds }
      if let indicatorFrame = layout.replyIndicatorFrame,
        let replyIndicatorView, !replyIndicatorView.isHidden
      {
        setFrame(replyIndicatorView, to: indicatorFrame, origin: origin)
      }
      setFrame(textView, to: layout.textFrame, origin: origin)
      if let lineFrame = layout.languageLineFrame, let languageLineView, !languageLineView.isHidden {
        setFrame(languageLineView, to: lineFrame, origin: origin)
      }
      if let embedLayout = layout.embedLayout {
        layoutEmbed(embedLayout, origin: origin)
      }
      setFrame(actionBar, to: layout.actionBarFrame, origin: origin)
      if let control = knownLikersControl, !control.isHidden {
        let bar = layout.actionBarFrame
        let frame = CGRect(x: bar.minX, y: bar.maxY, width: bar.width, height: control.rowHeight)
        setFrame(control, to: frame, origin: origin)
      }
      let glyph = local(layout.optionsButtonFrame, origin: origin)
      if optionsGlyph.frame != glyph { optionsGlyph.frame = glyph }
      // Keep the glyph and the header text in place. A parent post starts at the
      // edge of its own container, so keep the whole touch target inside that view.
      let targetWidth = max(glyph.width, ControlHeight.minHitTarget)
      let targetHeight = max(glyph.height, optionsButtonIntrinsicHeight, ControlHeight.minHitTarget)
      let buttonTarget = CGRect(
        x: min(glyph.midX - targetWidth / 2, hostView.bounds.maxX - targetWidth),
        y: max(glyph.midY - targetHeight / 2, hostView.bounds.minY),
        width: targetWidth,
        height: targetHeight
      )
      if optionsButton.frame != buttonTarget { optionsButton.frame = buttonTarget }
    }

    private func layoutEmbed(_ embedLayout: FeedRowEmbedLayout, origin: CGPoint) {
      switch embedLayout {
      case .images(let images):
        setFrame(imageGridView, to: images.frame, origin: origin)
      case .external(let external):
        setFrame(externalEmbedView, to: external.frame, origin: origin)
      case .quote(let quote):
        setFrame(quoteCardView, to: quote.frame, origin: origin)
      case .recordWithMedia(let media, let quote):
        setFrame(imageGridView, to: media.frame, origin: origin)
        setFrame(quoteCardView, to: quote.frame, origin: origin)
      case .video(let videoFrame):
        setFrame(videoEmbedView, to: videoFrame, origin: origin)
      case .recordWithVideo(let videoFrame, let quote):
        setFrame(videoEmbedView, to: videoFrame, origin: origin)
        setFrame(quoteCardView, to: quote.frame, origin: origin)
      case .recordWithExternal(let external, let quote):
        setFrame(externalEmbedView, to: external.frame, origin: origin)
        setFrame(quoteCardView, to: quote.frame, origin: origin)
      case .galleryCarousel(let galleryFrame):
        setFrame(galleryCarouselView, to: galleryFrame, origin: origin)
      case .recordWithGallery(let galleryFrame, let quote):
        setFrame(galleryCarouselView, to: galleryFrame, origin: origin)
        setFrame(quoteCardView, to: quote.frame, origin: origin)
      }
    }

    // MARK: - Hit-Testing

    /// Whether a tap at `point` (in `hostView` coordinates) opens the post.
    /// - Parameters:
    ///   - point: Tap location in `hostView` coordinates.
    ///   - excludedView: Optional host-owned interactive view (such as `repostBannerView`) whose
    ///     descendants handle their own taps instead of opening the post.
    func tapOpensPost(at point: CGPoint, excluding excludedView: UIView? = nil) -> Bool {
      guard let hostView, let hit = hostView.hitTest(point, with: nil) else { return false }
      if isHitInInteractiveChild(hit, excluding: excludedView) { return false }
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

    private func isHitInInteractiveChild(_ hit: UIView, excluding excludedView: UIView?) -> Bool {
      if hit.isDescendant(of: avatarView) { return true }
      let interactiveChildren: [UIView?] = [
        excludedView,
        replyIndicatorView,
        languageLineView,
        imageGridView,
        externalEmbedView,
        quoteCardView,
        videoEmbedView,
        galleryCarouselView
      ]
      return interactiveChildren.contains { view in
        guard let view, !view.isHidden else { return false }
        return hit.isDescendant(of: view)
      }
    }

    // MARK: - Helpers

    func setFrame(_ view: UIView?, to rect: CGRect, origin: CGPoint) {
      guard let view else { return }
      let target = local(rect, origin: origin)
      if view.frame != target { view.frame = target }
    }

    func local(_ rect: CGRect, origin: CGPoint) -> CGRect {
      origin == .zero ? rect : rect.offsetBy(dx: -origin.x, dy: -origin.y)
    }

    /// The name VoiceOver reads for the avatar, as `AuthorAvatarColumn` builds it: the display
    /// name, or "@handle" when there is none.
    private static func avatarAccessibilityName(for author: AppBskyActorDefs.ProfileViewBasic) -> String {
      if let displayName = author.displayName, !displayName.isEmpty { return displayName }
      return "@\(author.handle.description)"
    }
  }
#endif
