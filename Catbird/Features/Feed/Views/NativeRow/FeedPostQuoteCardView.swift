#if os(iOS)
import AVFoundation
import Petrel
import UIKit

// MARK: - Feed Post Quote Card View

/// Pure UIKit quoted post card for native feed rows (`app.bsky.embed.record#view` with
/// `viewRecord`, and the quote half of `recordWithMedia#view`).
/// Mirrors `RecordEmbedView.quotedPostView` with `.catbirdCard(.embed)` surface & border tokens,
/// 20pt circular avatar, secondary-scaled author header line, quoted body text, optional nested
/// 1–4 image grid (`FeedPostImageGridView`) or nested link card, and tap-to-open-quoted-post routing.
final class FeedPostQuoteCardView: UIView, UIGestureRecognizerDelegate {
  private let avatarView = FeedPostAvatarView()
  private let nameLabel = UILabel()
  private let badgeView = UIImageView()
  private var automationBadgeView: UIImageView?
  private var automationBadgeSide: CGFloat = 0
  private let handleLabel = UILabel()
  private let timeLabel = UILabel()
  private let bodyLabel = UILabel()
  private var imagesView: FeedPostImageGridView?
  private var externalView: FeedPostExternalEmbedView?
  private var videoView: FeedPostVideoEmbedView?
    private var galleryView: FeedPostGalleryCarouselView?
    private var staleQuoteButton: UIButton?
    private var currentStaleQuote: StaleQuoteState?
    private var lastHasStaleQuote = false

  private var badgeKind: VerificationBadgeKind?
  private var badgeSymbolSide: CGFloat = 0
  private var appliedNameText: NSAttributedString?
  private var appliedHandleText: NSAttributedString?
  private var appliedTimeText: NSAttributedString?
  private var appliedBodyText: NSAttributedString?
  private var currentURI: ATProtocolURI?
  private var currentColors: NativeFeedRowCardColors = .fallback
  private var appliedColors: NativeFeedRowCardColors?
  private var currentQuotedImages: [AppBskyEmbedImages.ViewImage]?
    /// Passed on to a quoted gallery, which jumps between photos instead of scrolling.
    var reducesMotion = false
  private var lastHasNestedMedia = false
  private var lastHasNestedExternal = false
  private var lastHasNestedVideo = false
    private var lastHasNestedGallery = false
  private lazy var cardTap = UITapGestureRecognizer(target: self, action: #selector(quoteTapped))
  private let accessibilityContainerView = QuoteCardAccessibilityElementView()

  private lazy var nestedImageSelectHandler: (Int) -> Void = { [weak self] index in
    guard let self, let images = self.currentQuotedImages else { return }
    if let onSelectQuotedImageWithZoom = self.onSelectQuotedImageWithZoom {
        let gallery = self.lastHasNestedGallery ? self.galleryView : nil
        let zoomSource = gallery?.makeZoomSource(for: images) ?? self.imagesView?.makeZoomSource(for: images)
        let placeholders = gallery?.displayedImagesByID() ?? self.imagesView?.displayedImagesByID() ?? [:]
      onSelectQuotedImageWithZoom(images, index, zoomSource, placeholders)
    } else {
      self.onSelectQuotedImage?(images, index)
    }
  }
  private lazy var nestedAltTextHandler: (String) -> Void = { [weak self] alt in
    self?.onShowAltText?(alt)
  }
  private lazy var nestedExternalLinkHandler: (URL) -> Void = { [weak self] url in
    self?.onOpenLink?(url)
  }
  private lazy var nestedFullscreenVideoHandler: (AVPlayer, VideoModel) -> Void = { [weak self] player, model in
    guard let self else { return }
    if let onOpenFullscreenVideoWithZoom = self.onOpenFullscreenVideoWithZoom {
      let zoomSource = self.videoView?.makeZoomSource(for: model.id)
      onOpenFullscreenVideoWithZoom(player, model, zoomSource)
    } else {
      self.onOpenFullscreenVideo?(player, model)
    }
  }

  var onOpenQuotedPost: ((ATProtocolURI) -> Void)?
    var onTapStaleQuote: ((StaleQuoteState) -> Void)?
  var onSelectQuotedImage: (([AppBskyEmbedImages.ViewImage], Int) -> Void)?
  var onSelectQuotedImageWithZoom: (([AppBskyEmbedImages.ViewImage], Int, NativeRowMediaZoomSource?, [String: UIImage]) -> Void)?
  var onShowAltText: ((String) -> Void)?
  var onOpenLink: ((URL) -> Void)?
  var onOpenFullscreenVideo: ((AVPlayer, VideoModel) -> Void)?
  var onOpenFullscreenVideoWithZoom: ((AVPlayer, VideoModel, NativeRowMediaZoomSource?) -> Void)?
  /// Where the nested link card's long-press preview comes from.
  weak var linkPreviewBrowser: LinkPreviewBrowsing? {
    didSet { externalView?.linkPreviewBrowser = linkPreviewBrowser }
  }

  var avatarViewForTesting: FeedPostAvatarView { avatarView }
  var nameLabelForTesting: UILabel { nameLabel }
  var bodyLabelForTesting: UILabel { bodyLabel }
  var imagesViewForTesting: FeedPostImageGridView? { imagesView }
  var externalViewForTesting: FeedPostExternalEmbedView? { externalView }
  var videoViewForTesting: FeedPostVideoEmbedView? { videoView }
    // periphery:ignore - verified by FeedPostQuotedGalleryTests.
    var galleryViewForTesting: FeedPostGalleryCarouselView? { galleryView }

  func didEnterViewport(appSettings: AppSettings) {
    if let videoView, !videoView.isHidden {
      videoView.didEnterViewport(appSettings: appSettings)
    }
  }

  func didLeaveViewport() {
    if let videoView, !videoView.isHidden {
      videoView.didLeaveViewport()
    }
  }

  var accessibilityContainerViewForTesting: UIView { accessibilityContainerView }

  private static let cardRadius: Radius = .lg
  private static let nestedEmbedRadius: Radius = cardRadius.concentricInner(inset: FeedRowMetrics.quoteCardPadding)

  override init(frame: CGRect) {
    super.init(frame: frame)
    clipsToBounds = true
    applyCatbirdCornerRadius(Self.cardRadius)

    // Tapping anywhere on the quote card (including the mini avatar) opens the quoted post,
    // matching RecordEmbedView's Button wrapping the whole card.
    avatarView.isUserInteractionEnabled = false
    avatarView.isAccessibilityElement = false
    addSubview(avatarView)

    for label in [nameLabel, handleLabel, timeLabel] {
      label.numberOfLines = 1
      label.isAccessibilityElement = false
      addSubview(label)
    }
    nameLabel.lineBreakMode = .byTruncatingTail
    handleLabel.lineBreakMode = .byTruncatingTail
    handleLabel.isHidden = true
    timeLabel.lineBreakMode = .byClipping

    badgeView.contentMode = .scaleAspectFit
    badgeView.isAccessibilityElement = false
    badgeView.isHidden = true
    addSubview(badgeView)

    bodyLabel.numberOfLines = 0
    bodyLabel.lineBreakMode = .byWordWrapping
    bodyLabel.isAccessibilityElement = false
    bodyLabel.isHidden = true
    addSubview(bodyLabel)

    accessibilityContainerView.isUserInteractionEnabled = false
    accessibilityContainerView.isAccessibilityElement = true
    accessibilityContainerView.accessibilityTraits = .button
    accessibilityContainerView.accessibilityHint = String(
      localized: "Opens quoted post", comment: "VoiceOver hint for tapping a quoted post card")
    accessibilityContainerView.onActivate = { [weak self] in
      self?.performOpenQuotedPost() ?? false
    }
    addSubview(accessibilityContainerView)

    cardTap.delegate = self
    addGestureRecognizer(cardTap)

    registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) {
      [weak self] (_: FeedPostQuoteCardView, _: UITraitCollection) in
      self?.applyBorderColor()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func configure(
    _ content: NativeFeedRowEmbedContent.QuoteContent,
    layout: FeedRowEmbedLayout.QuoteLayout,
    typography: FeedRowTypography,
    colors: NativeFeedRowCardColors,
    largerAltTextBadges: Bool,
    autoplayVideos: Bool = true
  ) {
    currentURI = content.uri
    currentColors = colors
    if appliedColors != colors {
      appliedColors = colors
      backgroundColor = colors.cardSurface
      layer.borderWidth = colors.cardBorderWidth
      applyBorderColor()
    }

    if avatarView.frame != layout.avatarFrame {
      avatarView.frame = layout.avatarFrame
    }
    avatarView.configure(
      url: content.avatarURL,
      pointSize: FeedRowMetrics.quoteAvatarSize,
      scale: traitCollection.displayScale,
      accessibilityName: content.displayName.isEmpty ? content.handle : content.displayName,
        identity: FeedPostAvatarView.Identity(
          did: content.authorDID, displayName: content.displayName, handle: content.handle, font: typography.name),
      precomputedRequest: content.avatarRequest,
      precomputedScale: content.avatarRequestScale
    )

      let resolvedNameFrame = typography.quoteNameLine?.labelFrame(textFrame: layout.nameFrame) ?? layout.nameFrame
      if nameLabel.frame != resolvedNameFrame {
        nameLabel.frame = resolvedNameFrame
      }
    let resolvedNameAttr = content.nameAttributedText ?? NSAttributedString(
      string: content.displayName,
      attributes: Self.quoteHeaderAttributes(
        font: typography.quoteName, kerning: typography.quoteNameExtraTracking,
        color: colors.text, paragraphStyle: typography.quoteNameParagraphStyle))
    if appliedNameText !== resolvedNameAttr {
      appliedNameText = resolvedNameAttr
      nameLabel.attributedText = resolvedNameAttr
    }

    if let badgeFrame = layout.badgeFrame, let verification = content.verification {
      if badgeKind != verification || badgeSymbolSide != badgeFrame.height {
        badgeKind = verification
        badgeSymbolSide = badgeFrame.height
        badgeView.image = NativeRowSymbolCache.image(
          systemName: verification.symbolName, pointSize: badgeFrame.height)
      }
      if badgeView.tintColor !== colors.accentChrome {
        badgeView.tintColor = colors.accentChrome
      }
      if badgeView.frame != badgeFrame {
        badgeView.frame = badgeFrame
      }
      if badgeView.isHidden { badgeView.isHidden = false }
    } else if !badgeView.isHidden {
      badgeView.isHidden = true
    }

    if let automationBadgeFrame = layout.automationBadgeFrame, content.isAutomated {
      let badge = ensureAutomationBadgeView()
      if automationBadgeSide != automationBadgeFrame.height {
        automationBadgeSide = automationBadgeFrame.height
        badge.image = NativeRowSymbolCache.automationBadgeImage(side: automationBadgeFrame.height)
      }
      if badge.tintColor !== colors.metadata {
        badge.tintColor = colors.metadata
      }
      if badge.frame != automationBadgeFrame {
        badge.frame = automationBadgeFrame
      }
      if badge.isHidden { badge.isHidden = false }
    } else if let badge = automationBadgeView, !badge.isHidden {
      badge.isHidden = true
    }

    if let handleFrame = layout.handleFrame {
        let resolvedHandleFrame = typography.quoteMetadataLine?.labelFrame(textFrame: handleFrame) ?? handleFrame
        if handleLabel.frame != resolvedHandleFrame {
          handleLabel.frame = resolvedHandleFrame
        }
      let resolvedHandleAttr = content.handleAttributedText ?? NSAttributedString(
        string: content.handle,
        attributes: Self.quoteHeaderAttributes(
          font: typography.quoteMetadata,
          kerning: typography.kerning + typography.quoteMetadataExtraTracking,
          color: colors.metadata,
          paragraphStyle: typography.quoteHandleParagraphStyle))
      if appliedHandleText !== resolvedHandleAttr {
        appliedHandleText = resolvedHandleAttr
        handleLabel.attributedText = resolvedHandleAttr
      }
      if handleLabel.isHidden { handleLabel.isHidden = false }
    } else if !handleLabel.isHidden {
      handleLabel.isHidden = true
    }

      let resolvedTimeFrame = typography.quoteMetadataLine?.labelFrame(textFrame: layout.timeFrame) ?? layout.timeFrame
      if timeLabel.frame != resolvedTimeFrame {
        timeLabel.frame = resolvedTimeFrame
      }
    let resolvedTimeAttr = content.timeAttributedText ?? NSAttributedString(
      string: "·  " + content.timeText,
      attributes: Self.quoteHeaderAttributes(
        font: typography.quoteMetadata, kerning: typography.quoteMetadataExtraTracking,
        color: colors.metadata, paragraphStyle: typography.quoteTimeParagraphStyle))
    if appliedTimeText !== resolvedTimeAttr {
      appliedTimeText = resolvedTimeAttr
      timeLabel.attributedText = resolvedTimeAttr
    }

    if let textFrame = layout.textFrame, let bodyAttr = content.bodyAttributedText {
      let resolvedBodyFrame = typography.bodyLine?.labelFrame(textFrame: textFrame) ?? textFrame
      if bodyLabel.frame != resolvedBodyFrame {
        bodyLabel.frame = resolvedBodyFrame
      }
        if appliedBodyText !== bodyAttr {
          appliedBodyText = bodyAttr
          bodyLabel.attributedText = bodyAttr
        }
      if bodyLabel.isHidden { bodyLabel.isHidden = false }
    } else if !bodyLabel.isHidden {
      bodyLabel.isHidden = true
    }

    var hasMedia = false
    if let imagesContent = content.images, let imagesLayout = layout.imagesLayout {
      hasMedia = true
      currentQuotedImages = imagesContent.images
      let grid: FeedPostImageGridView
      if let existing = imagesView {
        grid = existing
      } else {
        let created = FeedPostImageGridView()
        created.setCornerRadius(Self.nestedEmbedRadius)
        addSubview(created)
        imagesView = created
        grid = created
      }
      if grid.frame != imagesLayout.frame {
        grid.frame = imagesLayout.frame
      }
      if grid.isHidden { grid.isHidden = false }
      grid.configure(
        images: imagesContent.images,
          thumbURLs: imagesContent.thumbURLs,
        layout: imagesLayout,
        typography: typography,
        colors: colors,
        largerAltTextBadges: largerAltTextBadges
      )
      grid.onSelectImage = nestedImageSelectHandler
      grid.onShowAltText = nestedAltTextHandler
    } else {
      currentQuotedImages = nil
      if let existing = imagesView, !existing.isHidden {
        existing.prepareForReuse()
        existing.isHidden = true
      }
    }

      let hasGallery = configureNestedGallery(content, layout: layout, typography: typography, colors: colors)
      let hasStaleQuote = configureStaleQuoteChip(content, layout: layout, typography: typography, colors: colors)

    var hasExternal = false
    if let extContent = content.external, let extLayout = layout.externalLayout {
      hasExternal = true
      let card: FeedPostExternalEmbedView
      if let existing = externalView {
        card = existing
      } else {
        let created = FeedPostExternalEmbedView()
        created.setCornerRadius(Self.nestedEmbedRadius)
        addSubview(created)
        externalView = created
        card = created
      }
      if card.frame != extLayout.frame {
        card.frame = extLayout.frame
      }
      if card.isHidden { card.isHidden = false }
      card.configure(extContent, layout: extLayout, typography: typography, colors: colors)
      card.onOpenLink = nestedExternalLinkHandler
      card.linkPreviewBrowser = linkPreviewBrowser
    } else if let existing = externalView, !existing.isHidden {
      existing.prepareForReuse()
      existing.isHidden = true
    }

    var hasVideo = false
    if let videoContent = content.video, let videoFrame = layout.videoFrame {
      hasVideo = true
      let video: FeedPostVideoEmbedView
      if let existing = videoView {
        video = existing
      } else {
        let created = FeedPostVideoEmbedView()
        created.setCornerRadius(Self.nestedEmbedRadius)
        addSubview(created)
        videoView = created
        video = created
      }
      if video.frame != videoFrame {
        video.frame = videoFrame
      }
      if video.isHidden { video.isHidden = false }
      video.configure(
        videoContent, targetSize: videoFrame.size, typography: typography,
        colors: colors, autoplayVideos: autoplayVideos, largerAltTextBadges: largerAltTextBadges)
      video.onOpenFullscreenVideo = nestedFullscreenVideoHandler
    } else if let existing = videoView, !existing.isHidden {
      existing.prepareForReuse()
      existing.isHidden = true
    }

    let authorTitle = content.displayName.isEmpty ? content.handle : content.displayName
    accessibilityContainerView.configureAccessibility(
      authorTitle: authorTitle,
      isAutomated: content.isAutomated,
      timeAccessibilityLabel: content.timeAccessibilityLabel,
      bodyText: content.bodyAttributedText?.string)
    let a11yFrame = CGRect(
      x: 0, y: 0, width: layout.frame.width,
      height: layout.imagesLayout?.frame.minY
        ?? layout.externalLayout?.frame.minY
        ?? layout.videoFrame?.minY
          ?? layout.galleryFrame?.minY
          ?? layout.staleChipFrame?.minY
        ?? layout.frame.height
    )
    if accessibilityContainerView.frame != a11yFrame {
      accessibilityContainerView.frame = a11yFrame
    }
    if accessibilityElements == nil
      || lastHasNestedMedia != hasMedia
      || lastHasNestedExternal != hasExternal
        || lastHasNestedVideo != hasVideo
        || lastHasNestedGallery != hasGallery
        || lastHasStaleQuote != hasStaleQuote
      {
      lastHasNestedMedia = hasMedia
      lastHasNestedExternal = hasExternal
      lastHasNestedVideo = hasVideo
        lastHasNestedGallery = hasGallery
        lastHasStaleQuote = hasStaleQuote
      var a11yElements: [Any] = [accessibilityContainerView]
      if hasMedia, let imagesView { a11yElements.append(imagesView) }
      if hasExternal, let externalView { a11yElements.append(externalView) }
      if hasVideo, let videoView { a11yElements.append(videoView) }
        if hasGallery, let galleryView { a11yElements.append(galleryView) }
        if hasStaleQuote, let staleQuoteButton { a11yElements.append(staleQuoteButton) }
      accessibilityElements = a11yElements
    }
  }

    private func configureStaleQuoteChip(
      _ content: NativeFeedRowEmbedContent.QuoteContent,
      layout: FeedRowEmbedLayout.QuoteLayout,
      typography: FeedRowTypography,
      colors: NativeFeedRowCardColors
    ) -> Bool {
      guard let staleQuote = content.staleQuote, let chipFrame = layout.staleChipFrame else {
        currentStaleQuote = nil
        if let button = staleQuoteButton, !button.isHidden {
          button.isHidden = true
        }
        return false
      }
      currentStaleQuote = staleQuote
      let button = ensureStaleQuoteButton()
      if button.frame != chipFrame {
        button.frame = chipFrame
      }
      ATProtoDeveloperMenuActions.applyStaleQuoteConfiguration(
        to: button,
        staleQuote: staleQuote,
        showsCIDDiff: content.showsStaleQuoteCIDDiff,
        style: StaleQuoteButtonStyle(typography: typography, colors: colors)
      )
      if button.isHidden { button.isHidden = false }
      return true
    }

    private func ensureStaleQuoteButton() -> UIButton {
      if let staleQuoteButton { return staleQuoteButton }
      let button = UIButton(type: .system)
      button.applyCatbirdCornerRadius(.md)
      button.accessibilityIdentifier = "quote.staleCidChip"
      button.addTarget(self, action: #selector(staleQuoteTapped), for: .touchUpInside)
      addSubview(button)
      staleQuoteButton = button
      return button
    }

    @objc private func staleQuoteTapped() {
      guard let currentStaleQuote else { return }
      PlatformHaptics.selection()
      onTapStaleQuote?(currentStaleQuote)
    }

    /// Shows a quoted gallery of five or more photos as a carousel, or hides the one a reused card had.
    private func configureNestedGallery(
      _ content: NativeFeedRowEmbedContent.QuoteContent,
      layout: FeedRowEmbedLayout.QuoteLayout,
      typography: FeedRowTypography,
      colors: NativeFeedRowCardColors
    ) -> Bool {
      guard let gallery = content.gallery, let galleryFrame = layout.galleryFrame else {
        hideNestedGalleryIfNeeded()
        return false
      }
      currentQuotedImages = gallery.images
      let carousel = ensureGalleryView()
      carousel.reducesMotion = reducesMotion
      if carousel.frame != galleryFrame { carousel.frame = galleryFrame }
      if carousel.isHidden { carousel.isHidden = false }
      carousel.configure(
        images: gallery.images,
        thumbURLs: gallery.thumbURLs,
        height: galleryFrame.height,
        typography: typography,
        colors: colors
      )
      carousel.onSelectImage = nestedImageSelectHandler
      return true
    }

    private func ensureGalleryView() -> FeedPostGalleryCarouselView {
      if let galleryView { return galleryView }
      let created = FeedPostGalleryCarouselView()
      created.setCornerRadius(Self.nestedEmbedRadius)
      created.applyCatbirdCornerRadius(Self.nestedEmbedRadius)
      addSubview(created)
      galleryView = created
      return created
    }

    private func hideNestedGalleryIfNeeded() {
      guard let galleryView, !galleryView.isHidden else { return }
      galleryView.prepareForReuse()
      galleryView.isHidden = true
    }

  func prepareForReuse() {
    currentURI = nil
    currentQuotedImages = nil
      currentStaleQuote = nil
    onOpenQuotedPost = nil
      onTapStaleQuote = nil
    onSelectQuotedImage = nil
    onSelectQuotedImageWithZoom = nil
    onShowAltText = nil
    onOpenLink = nil
    onOpenFullscreenVideo = nil
    onOpenFullscreenVideoWithZoom = nil
    avatarView.prepareForCellReuse()
    if let imagesView, !imagesView.isHidden {
      imagesView.prepareForReuse()
      imagesView.isHidden = true
    }
    if let externalView, !externalView.isHidden {
      externalView.prepareForReuse()
      externalView.isHidden = true
    }
    if let videoView, !videoView.isHidden {
      videoView.prepareForReuse()
      videoView.isHidden = true
    }
      hideNestedGalleryIfNeeded()
      if let staleQuoteButton, !staleQuoteButton.isHidden {
        staleQuoteButton.isHidden = true
      }
    accessibilityContainerView.resetAccessibility()
    lastHasNestedMedia = false
    lastHasNestedExternal = false
    lastHasNestedVideo = false
      lastHasNestedGallery = false
      lastHasStaleQuote = false
    accessibilityElements = nil
  }

  func clearImages() {
    avatarView.prepareForReuse()
    imagesView?.clearImages()
    externalView?.clearImages()
    videoView?.clearImages()
      galleryView?.clearImages()
  }

  private func ensureAutomationBadgeView() -> UIImageView {
    if let automationBadgeView { return automationBadgeView }
    let view = UIImageView()
    view.contentMode = .scaleAspectFit
    view.isAccessibilityElement = false
    view.isHidden = true
    addSubview(view)
    automationBadgeView = view
    return view
  }

  private func applyBorderColor() {
    layer.borderColor = currentColors.cardBorder.resolvedColor(with: traitCollection).cgColor
  }

  private static func quoteHeaderAttributes(
    font: UIFont, kerning: CGFloat, color: UIColor, paragraphStyle: NSParagraphStyle?
  ) -> [NSAttributedString.Key: Any] {
    if let paragraphStyle {
      return [.font: font, .kern: kerning, .foregroundColor: color, .paragraphStyle: paragraphStyle]
    }
    return [.font: font, .kern: kerning, .foregroundColor: color]
  }

  /// Let taps inside nested quoted media or link cards reach their own views instead of opening
  /// the quoted post.
  override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
    guard gestureRecognizer === cardTap else { return super.gestureRecognizerShouldBegin(gestureRecognizer) }
      return !nestedMediaContains(gestureRecognizer.location(in: self))
  }

    private func nestedMediaContains(_ point: CGPoint) -> Bool {
      let nested: [UIView?] = [imagesView, externalView, videoView, galleryView, staleQuoteButton]
      return nested.contains { view in
        guard let view, !view.isHidden else { return false }
        return view.frame.contains(point)
      }
    }

    // periphery:ignore - verified by FeedPostQuotedGalleryTests.
    func nestedMediaContainsForTesting(_ point: CGPoint) -> Bool { nestedMediaContains(point) }

  @objc private func quoteTapped() {
    _ = performOpenQuotedPost()
  }

  private func performOpenQuotedPost() -> Bool {
    guard let currentURI, let onOpenQuotedPost else { return false }
    onOpenQuotedPost(currentURI)
    return true
  }

  override func accessibilityActivate() -> Bool {
    performOpenQuotedPost()
  }
}

/// Non-interactive VoiceOver element for the quote card body whose activation opens the quoted post.
/// Computes its localized spoken label lazily so scroll-time cell configuration allocates nothing.
private final class QuoteCardAccessibilityElementView: UIView {
  var onActivate: (() -> Bool)?
  private var authorTitle: String?
  private var isAutomated = false
  private var timeAccessibilityLabel: String?
  private var bodyText: String?
  private var cachedLabel: String?

  func configureAccessibility(
    authorTitle: String, isAutomated: Bool = false, timeAccessibilityLabel: String, bodyText: String?
  ) {
    self.authorTitle = authorTitle
    self.isAutomated = isAutomated
    self.timeAccessibilityLabel = timeAccessibilityLabel
    self.bodyText = bodyText
    self.cachedLabel = nil
  }

  func resetAccessibility() {
    authorTitle = nil
    isAutomated = false
    timeAccessibilityLabel = nil
    bodyText = nil
    cachedLabel = nil
  }

  override var accessibilityLabel: String? {
    get {
      if let cachedLabel { return cachedLabel }
      guard let authorTitle, let timeAccessibilityLabel else { return nil }
      let attributedAuthor = isAutomated ? "\(authorTitle), \(AutomationBadge.accessibilityLabel)" : authorTitle
      let prefix = String(
        localized: "Quoted post by \(attributedAuthor), \(timeAccessibilityLabel)",
        comment: "VoiceOver prefix for a quoted post card"
      )
      let resolved: String
      if let bodyText, !bodyText.isEmpty {
        resolved = "\(prefix). \(bodyText)"
      } else {
        resolved = prefix
      }
      cachedLabel = resolved
      return resolved
    }
    set {
      cachedLabel = newValue
      super.accessibilityLabel = newValue
    }
  }

  override func accessibilityActivate() -> Bool {
    onActivate?() ?? false
  }
}
#endif
