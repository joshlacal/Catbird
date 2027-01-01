#if os(iOS)
  import Petrel
  import UIKit

  // MARK: - Embed Configuration & Lazy Subviews

  extension NativePostSectionController {
    func configureEmbed(
      _ embed: NativeFeedRowEmbedContent?,
      layout: FeedRowEmbedLayout?,
      content: NativePostSectionContent,
      context: NativePostSectionConfigureContext
    ) -> NativePostEmbedFlags {
      let flags =
        leafEmbedFlags(embed, layout: layout, content: content, context: context)
        ?? activeEmbedFlags(embed, layout: layout, content: content, context: context)
      hideUnusedEmbeds(keeping: flags)
      return flags
    }

    /// Shows an embed that a SwiftUI view draws. `nil` for one the row draws itself.
    private func leafEmbedFlags(
      _ embed: NativeFeedRowEmbedContent?,
      layout: FeedRowEmbedLayout?,
      content: NativePostSectionContent,
      context: NativePostSectionConfigureContext
    ) -> NativePostEmbedFlags? {
      guard case .leaf(let leaf, let quoteContent)? = embed, case .leaf(let frame, let quoteLayout)? = layout
      else { return nil }
      showLeaf(leaf, in: .embed, frame: frame, origin: context.origin)
      if let quoteContent, let quoteLayout {
        showQuoteCard(quoteContent, layout: quoteLayout, content: content, context: context)
      }
      return NativePostEmbedFlags(hasQuoteCard: quoteContent != nil && quoteLayout != nil, hasLeaf: true)
    }

    private func activeEmbedFlags(
      _ embed: NativeFeedRowEmbedContent?,
      layout: FeedRowEmbedLayout?,
      content: NativePostSectionContent,
      context: NativePostSectionConfigureContext
    ) -> NativePostEmbedFlags {
      switch (embed, layout) {
      case (.images(let imgContent)?, .images(let imgLayout)?):
        showImageGrid(
          images: imgContent.images, thumbURLs: imgContent.thumbURLs, layout: imgLayout,
          content: content, context: context)
        return NativePostEmbedFlags(hasImageGrid: true)

      case (.external(let extContent)?, .external(let extLayout)?):
        showExternalEmbed(extContent, layout: extLayout, content: content, context: context)
        return NativePostEmbedFlags(hasExternalEmbed: true)

      case (.quote(let quoteContent)?, .quote(let quoteLayout)?):
        showQuoteCard(quoteContent, layout: quoteLayout, content: content, context: context)
        return NativePostEmbedFlags(hasQuoteCard: true)

      case (.recordWithMedia(let mediaContent, let quoteContent)?, .recordWithMedia(let mediaLayout, let quoteLayout)?):
        showImageGrid(
          images: mediaContent.images, thumbURLs: mediaContent.thumbURLs, layout: mediaLayout,
          content: content, context: context)
        showQuoteCard(quoteContent, layout: quoteLayout, content: content, context: context)
        return NativePostEmbedFlags(hasImageGrid: true, hasQuoteCard: true)

      case (.video(let videoContent)?, .video(let videoFrame)?):
        showVideoEmbed(videoContent, frame: videoFrame, content: content, context: context)
        return NativePostEmbedFlags(hasVideoEmbed: true)

      case (.recordWithVideo(let videoContent, let quoteContent)?, .recordWithVideo(let videoFrame, let quoteLayout)?):
        showVideoEmbed(videoContent, frame: videoFrame, content: content, context: context)
        showQuoteCard(quoteContent, layout: quoteLayout, content: content, context: context)
        return NativePostEmbedFlags(hasQuoteCard: true, hasVideoEmbed: true)

      case (
        .recordWithExternal(let extContent, let quoteContent)?, .recordWithExternal(let extLayout, let quoteLayout)?
      ):
        showExternalEmbed(extContent, layout: extLayout, content: content, context: context)
        showQuoteCard(quoteContent, layout: quoteLayout, content: content, context: context)
        return NativePostEmbedFlags(hasExternalEmbed: true, hasQuoteCard: true)

      case (.galleryCarousel(let galleryContent)?, .galleryCarousel(let galleryFrame)?):
        showGalleryCarousel(
          images: galleryContent.images, thumbURLs: galleryContent.thumbURLs, frame: galleryFrame,
          content: content, context: context)
        return NativePostEmbedFlags(hasGalleryCarousel: true)

      case (
        .recordWithGallery(let galleryContent, let quoteContent)?,
        .recordWithGallery(let galleryFrame, let quoteLayout)?
      ):
        showGalleryCarousel(
          images: galleryContent.images, thumbURLs: galleryContent.thumbURLs, frame: galleryFrame,
          content: content, context: context)
        showQuoteCard(quoteContent, layout: quoteLayout, content: content, context: context)
        return NativePostEmbedFlags(hasQuoteCard: true, hasGalleryCarousel: true)

      default:
        return .none
      }
    }

    private func showImageGrid(
      images: [AppBskyEmbedImages.ViewImage],
      thumbURLs: [URL?],
      layout: FeedRowEmbedLayout.ImagesLayout,
      content: NativePostSectionContent,
      context: NativePostSectionConfigureContext
    ) {
      let grid = ensureImageGridView()
      currentPrimaryImages = images
      setFrame(grid, to: layout.frame, origin: context.origin)
      grid.configure(
        images: images, thumbURLs: thumbURLs, layout: layout, typography: context.typography,
        colors: content.cardColors, largerAltTextBadges: content.largerAltTextBadges)
      grid.onSelectImage = primaryImageSelectHandler
      grid.onShowAltText = altTextHandler
      if grid.isHidden { grid.isHidden = false }
    }

    private func showExternalEmbed(
      _ extContent: NativeFeedRowEmbedContent.ExternalContent,
      layout: FeedRowEmbedLayout.ExternalLayout,
      content: NativePostSectionContent,
      context: NativePostSectionConfigureContext
    ) {
      let card = ensureExternalEmbedView()
      setFrame(card, to: layout.frame, origin: context.origin)
      card.configure(extContent, layout: layout, typography: context.typography, colors: content.cardColors)
      card.onOpenLink = externalLinkHandler
      card.onPlay = externalPlayHandler
      card.linkPreviewBrowser = actions?.linkPreviewBrowser
      if card.isHidden { card.isHidden = false }
    }

    private func showQuoteCard(
      _ quoteContent: NativeFeedRowEmbedContent.QuoteContent,
      layout: FeedRowEmbedLayout.QuoteLayout,
      content: NativePostSectionContent,
      context: NativePostSectionConfigureContext
    ) {
      let card = ensureQuoteCardView()
      card.reducesMotion = content.actionBarState.reduceMotion
      setFrame(card, to: layout.frame, origin: context.origin)
      card.configure(
        quoteContent, layout: layout, typography: context.typography,
        colors: content.cardColors, largerAltTextBadges: content.largerAltTextBadges,
        autoplayVideos: content.autoplayVideos)
      card.onOpenQuotedPost = quoteOpenHandler
      card.onTapStaleQuote = staleQuoteTapHandler
      card.onSelectQuotedImageWithZoom = quoteImageSelectHandler
      card.onShowAltText = altTextHandler
      card.onOpenLink = externalLinkHandler
      card.onOpenFullscreenVideoWithZoom = quoteFullscreenVideoHandler
      card.linkPreviewBrowser = actions?.linkPreviewBrowser
      if card.isHidden { card.isHidden = false }
    }

    private func showVideoEmbed(
      _ videoContent: NativeFeedRowEmbedContent.VideoContent,
      frame: CGRect,
      content: NativePostSectionContent,
      context: NativePostSectionConfigureContext
    ) {
      let videoView = ensureVideoEmbedView()
      setFrame(videoView, to: frame, origin: context.origin)
      videoView.configure(
        videoContent, targetSize: frame.size, typography: context.typography,
        colors: content.cardColors, autoplayVideos: content.autoplayVideos,
        largerAltTextBadges: content.largerAltTextBadges)
      videoView.onOpenFullscreenVideo = primaryFullscreenVideoHandler
      videoView.onLinkedGifFailed = linkedGifFailedHandler
      if videoView.isHidden { videoView.isHidden = false }
    }

    private func showGalleryCarousel(
      images: [AppBskyEmbedImages.ViewImage],
      thumbURLs: [URL?],
      frame: CGRect,
      content: NativePostSectionContent,
      context: NativePostSectionConfigureContext
    ) {
      let carousel = ensureGalleryCarouselView()
      carousel.reducesMotion = content.actionBarState.reduceMotion
      currentPrimaryImages = images
      setFrame(carousel, to: frame, origin: context.origin)
      carousel.configure(
        images: images, thumbURLs: thumbURLs, height: frame.height,
        typography: context.typography, colors: content.cardColors)
      carousel.onSelectImage = primaryGallerySelectHandler
      if carousel.isHidden { carousel.isHidden = false }
    }

    private func hideUnusedEmbeds(keeping flags: NativePostEmbedFlags) {
      if !flags.hasImageGrid { hideImageGridIfNeeded() }
      if !flags.hasExternalEmbed { hideExternalEmbedIfNeeded() }
      if !flags.hasQuoteCard { hideQuoteCardIfNeeded() }
      if !flags.hasVideoEmbed { hideVideoEmbedIfNeeded() }
      if !flags.hasGalleryCarousel { hideGalleryCarouselIfNeeded() }
      if !flags.hasLeaf, let leaf = leafViews[.embed], leaf.leafID != nil { leaf.clear() }
    }

    // MARK: - Lazy Subview Allocation & Hiding

    func ensureReplyIndicatorView() -> FeedPostReplyIndicatorView {
      if let replyIndicatorView { return replyIndicatorView }
      let view = FeedPostReplyIndicatorView()
      hostView?.insertSubview(view, belowSubview: textView)
      replyIndicatorView = view
      return view
    }

    func hideReplyIndicatorIfNeeded() {
      if let view = replyIndicatorView, !view.isHidden {
        view.prepareForReuse()
        view.isHidden = true
      }
    }

    func ensureLanguageLineView() -> FeedPostLanguageLineView {
      if let languageLineView { return languageLineView }
      let view = FeedPostLanguageLineView()
      view.textHasLink = { [weak view, weak textView] point in
        guard let view, let textView else { return false }
        return textView.link(at: view.convert(point, to: textView)) != nil
      }
      hostView?.insertSubview(view, aboveSubview: textView)
      languageLineView = view
      return view
    }

    func hideLanguageLineIfNeeded() {
      if let view = languageLineView, !view.isHidden {
        view.prepareForReuse()
        view.isHidden = true
      }
    }

    func hideAllEmbedsIfNeeded() {
      hideImageGridIfNeeded()
      hideExternalEmbedIfNeeded()
      hideQuoteCardIfNeeded()
      hideVideoEmbedIfNeeded()
      hideGalleryCarouselIfNeeded()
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
  }
#endif
