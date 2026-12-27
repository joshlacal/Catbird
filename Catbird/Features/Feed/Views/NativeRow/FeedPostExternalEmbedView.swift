#if os(iOS)
import Nuke
import UIKit

// MARK: - Feed Post External Embed View

/// Pure UIKit web link preview card for native feed rows.
/// Mirrors `ExternalEmbedView.linkCardContent()` with `.catbirdCard(.embed)` surface & border
/// tokens, synchronous frame-0 Nuke thumbnail hits, precomputed title/description/authority
/// frames, and tap-to-open-URL routing.
final class FeedPostExternalEmbedView: UIView {
  private let thumbnailContainer = UIView()
  private let thumbnailImageView = UIImageView()
  private let thumbAuthorityPill = UIView()
  private let thumbAuthorityLabel = UILabel()
  private let noThumbIconView = UIImageView(image: UIImage(systemName: "arrow.up.right.square"))
  private let noThumbAuthorityLabel = UILabel()
  private let titleLabel = UILabel()
  private let descriptionLabel = UILabel()
    /// Made for the first playable link a row shows; most rows never need them.
    private var playBadge: FeedPostPlayBadge?
    private var playLine: PlayLine?
    /// Opens the link's player, or asks to load it, for a card whose tap isn't `onOpenLink`'s.
    var onPlay: (() -> Void)?
    private var opensInHostedRow = false
    private var showsPlayIcon = false
  private var task: ImageTask?
  private var requestToken = 0
  private var currentURL: URL?
  private var currentLayout: FeedRowEmbedLayout.ExternalLayout?
  private var currentColors: NativeFeedRowCardColors = .fallback
  private var appliedColors: NativeFeedRowCardColors?
  private var appliedNoThumbAuthorityText: NSAttributedString?
  private var appliedTitleText: NSAttributedString?
  private var appliedDescriptionText: NSAttributedString?
  private var cardCornerRadius: Radius = .md
  private var titleLinePlacement: AppLineHeightPlacement?
  private var descriptionLinePlacement: AppLineHeightPlacement?
  private var captionLinePlacement: AppLineHeightPlacement?
  private var a11yTitle: String?
  private var a11yDescription: String?
  private var a11yAuthority: String?
    private var a11yPlay: String?
  private var cachedAccessibilityLabel: String?

  var onOpenLink: ((URL) -> Void)? {
    didSet { linkMenu.openLink = onOpenLink }
  }
  /// Where the card's long-press preview comes from; `nil` shows no link menu.
  weak var linkPreviewBrowser: LinkPreviewBrowsing? {
    get { linkMenu.browser }
    set { linkMenu.browser = newValue }
  }
  /// The long-press menu: a live preview of the linked page with the link actions.
  private let linkMenu = LinkPreviewContextMenu()

  var thumbnailImageForTesting: UIImage? { thumbnailImageView.image }
  var titleLabelForTesting: UILabel { titleLabel }
  var descriptionLabelForTesting: UILabel { descriptionLabel }
  var thumbnailContainerForTesting: UIView { thumbnailContainer }
  var authorityPillForTesting: UIView { thumbAuthorityPill }
    var playBadgeForTesting: UIView? { playBadge }
    var playLineForTesting: UIView? { playLine }

  /// Updates the card's corner radius and derives concentric `.continuous` inner radii for its
  /// thumbnail container (`outer - externalCardPadding`) and authority pill (`thumb - Space.xs`).
  func setCornerRadius(_ radius: Radius) {
    cardCornerRadius = radius
    applyCatbirdCornerRadius(radius)
    let thumbRadius = radius.concentricInner(inset: FeedRowMetrics.externalCardPadding)
    thumbnailContainer.applyCatbirdCornerRadius(thumbRadius)
    thumbAuthorityPill.applyCatbirdCornerRadius(thumbRadius.concentricInner(inset: Space.xs))
  }

  override var accessibilityLabel: String? {
    get {
      if let cachedAccessibilityLabel { return cachedAccessibilityLabel }
      guard a11yTitle != nil || a11yDescription != nil || a11yAuthority != nil else { return nil }
      var parts: [String] = []
      if let a11yTitle, !a11yTitle.isEmpty { parts.append(a11yTitle) }
      if let a11yDescription, !a11yDescription.isEmpty { parts.append(a11yDescription) }
      if let a11yAuthority, !a11yAuthority.isEmpty { parts.append(a11yAuthority) }
        if let a11yPlay { parts.append(a11yPlay) }
      let resolved = parts.joined(separator: ", ")
      cachedAccessibilityLabel = resolved
      return resolved
    }
    set {
      cachedAccessibilityLabel = newValue
      super.accessibilityLabel = newValue
    }
  }

  override init(frame: CGRect) {
    super.init(frame: frame)
    clipsToBounds = true

    thumbnailContainer.clipsToBounds = true
    thumbnailContainer.isHidden = true
    addSubview(thumbnailContainer)

    thumbnailImageView.contentMode = .scaleAspectFill
    thumbnailImageView.clipsToBounds = true
    thumbnailContainer.addSubview(thumbnailImageView)

    thumbAuthorityPill.clipsToBounds = true
    thumbnailContainer.addSubview(thumbAuthorityPill)

    setCornerRadius(.md)

    thumbAuthorityLabel.numberOfLines = 1
    thumbAuthorityLabel.lineBreakMode = .byTruncatingTail
    thumbAuthorityPill.addSubview(thumbAuthorityLabel)

    noThumbIconView.contentMode = .scaleAspectFit
    noThumbIconView.isHidden = true
    addSubview(noThumbIconView)

    noThumbAuthorityLabel.numberOfLines = 0
    noThumbAuthorityLabel.lineBreakMode = .byWordWrapping
    noThumbAuthorityLabel.isHidden = true
    addSubview(noThumbAuthorityLabel)

    titleLabel.numberOfLines = 3
    titleLabel.lineBreakMode = .byTruncatingTail
    titleLabel.isHidden = true
    addSubview(titleLabel)

    descriptionLabel.numberOfLines = 2
    descriptionLabel.lineBreakMode = .byTruncatingTail
    descriptionLabel.isHidden = true
    addSubview(descriptionLabel)

    isAccessibilityElement = true
    accessibilityTraits = .button
    accessibilityIdentifier = "externalEmbed.linkCard"
    addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(cardTapped)))
    linkMenu.target = { [weak self] _ in
      guard let self, let url = self.currentURL, self.linkPreviewBrowser != nil else { return nil }
      return LinkPreviewContextMenu.Target(url: url, cornerRadius: self.cardCornerRadius)
    }
    addInteraction(linkMenu.interaction)

    registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitAccessibilityContrast.self]) {
      [weak self] (_: FeedPostExternalEmbedView, _: UITraitCollection) in
      self?.applyBorderColor()
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

  func configure(
    _ content: NativeFeedRowEmbedContent.ExternalContent,
    layout: FeedRowEmbedLayout.ExternalLayout,
    typography: FeedRowTypography,
    colors: NativeFeedRowCardColors
  ) {
    currentURL = content.url
      opensInHostedRow = content.opensInHostedRow
    currentLayout = layout
    currentColors = colors
    titleLinePlacement = typography.nameLine
    descriptionLinePlacement = typography.subheadlineLine
    captionLinePlacement = typography.captionLine

    if appliedColors != colors {
      appliedColors = colors
      backgroundColor = colors.cardSurface
      layer.borderWidth = colors.cardBorderWidth
      applyBorderColor()
    }

      configurePlay(content.playAttributedText, layout: layout, typography: typography, colors: colors)

    if let task {
      task.cancel()
      self.task = nil
    }
    requestToken &+= 1
    let token = requestToken

    if let thumbFrame = layout.thumbnailFrame, let thumbURL = content.thumbURL {
      if thumbnailContainer.isHidden { thumbnailContainer.isHidden = false }
      if !noThumbIconView.isHidden { noThumbIconView.isHidden = true }
      if !noThumbAuthorityLabel.isHidden { noThumbAuthorityLabel.isHidden = true }

      if thumbnailContainer.frame != thumbFrame {
        thumbnailContainer.frame = thumbFrame
      }
      if thumbnailImageView.frame != thumbnailContainer.bounds {
        thumbnailImageView.frame = thumbnailContainer.bounds
      }
      if thumbnailContainer.backgroundColor !== colors.mediaPlaceholder {
        thumbnailContainer.backgroundColor = colors.mediaPlaceholder
      }
      if thumbAuthorityPill.backgroundColor !== colors.mediaBadgeBackground {
        thumbAuthorityPill.backgroundColor = colors.mediaBadgeBackground
      }
      if thumbAuthorityLabel.font !== typography.caption {
        thumbAuthorityLabel.font = typography.caption
      }
      if thumbAuthorityLabel.textColor !== colors.mediaBadgeForeground {
        thumbAuthorityLabel.textColor = colors.mediaBadgeForeground
      }
      if thumbAuthorityLabel.text != content.authority {
        thumbAuthorityLabel.text = content.authority
      }
      layoutAuthorityPill(
        in: thumbnailContainer.bounds,
        authority: content.authority,
        typography: typography)

      // Match ExternalEmbedView's exact Nuke thumbnail cache key (400x210 aspectFill).
      let scale = max(traitCollection.displayScale, 1)
      let request = ImageRequestFactory.image(
        thumbURL,
        pointSize: CGSize(width: 400, height: 210),
        scale: scale,
        contentMode: .aspectFill
      )
      if let request, let cached = ImageLoadingManager.cachedImage(for: request) {
        if thumbnailImageView.image !== cached { thumbnailImageView.image = cached }
      } else if let request {
        if thumbnailImageView.image != nil { thumbnailImageView.image = nil }
        task = ImageLoadingManager.shared.pipeline.loadImage(with: request) { [weak self] result in
          guard let self, self.requestToken == token, case .success(let response) = result else { return }
          self.thumbnailImageView.image = response.image
        }
      } else if thumbnailImageView.image != nil {
        thumbnailImageView.image = nil
      }
    } else {
      if !thumbnailContainer.isHidden { thumbnailContainer.isHidden = true }
      if thumbnailImageView.image != nil { thumbnailImageView.image = nil }
      if let iconFrame = layout.noThumbIconFrame, let authFrame = layout.noThumbAuthorityFrame {
        if noThumbIconView.isHidden { noThumbIconView.isHidden = false }
        if noThumbAuthorityLabel.isHidden { noThumbAuthorityLabel.isHidden = false }
          let iconTint: UIColor = showsPlayIcon ? colors.accentChrome : colors.metadata
          if noThumbIconView.tintColor !== iconTint { noThumbIconView.tintColor = iconTint }
        if noThumbIconView.frame != iconFrame { noThumbIconView.frame = iconFrame }
        if appliedNoThumbAuthorityText !== content.authorityAttributedText {
          appliedNoThumbAuthorityText = content.authorityAttributedText
          noThumbAuthorityLabel.attributedText = content.authorityAttributedText
        }
        let targetAuthFrame = captionLinePlacement?.labelFrame(textFrame: authFrame) ?? authFrame
        if noThumbAuthorityLabel.frame != targetAuthFrame { noThumbAuthorityLabel.frame = targetAuthFrame }
      } else {
        if !noThumbIconView.isHidden { noThumbIconView.isHidden = true }
        if !noThumbAuthorityLabel.isHidden { noThumbAuthorityLabel.isHidden = true }
      }
    }

    if let titleFrame = layout.titleFrame, let titleAttr = content.titleAttributedText {
      if appliedTitleText !== titleAttr {
        appliedTitleText = titleAttr
        titleLabel.attributedText = titleAttr
      }
      let targetTitleFrame = titleLinePlacement?.labelFrame(textFrame: titleFrame) ?? titleFrame
      if titleLabel.frame != targetTitleFrame { titleLabel.frame = targetTitleFrame }
      if titleLabel.isHidden { titleLabel.isHidden = false }
    } else if !titleLabel.isHidden {
      titleLabel.isHidden = true
    }

    if let descFrame = layout.descriptionFrame, let descAttr = content.descriptionAttributedText {
      if appliedDescriptionText !== descAttr {
        appliedDescriptionText = descAttr
        descriptionLabel.attributedText = descAttr
      }
      let targetDescFrame = descriptionLinePlacement?.labelFrame(textFrame: descFrame) ?? descFrame
      if descriptionLabel.frame != targetDescFrame { descriptionLabel.frame = targetDescFrame }
      if descriptionLabel.isHidden { descriptionLabel.isHidden = false }
    } else if !descriptionLabel.isHidden {
      descriptionLabel.isHidden = true
    }

    a11yTitle = content.title
    a11yDescription = content.description
    a11yAuthority = content.authority
      a11yPlay = content.playAttributedText?.string
    cachedAccessibilityLabel = nil
  }

    private func configurePlay(
      _ text: NSAttributedString?,
      layout: FeedRowEmbedLayout.ExternalLayout,
      typography: FeedRowTypography,
      colors: NativeFeedRowCardColors
    ) {
      if showsPlayIcon != (text != nil) {
        showsPlayIcon = text != nil
        noThumbIconView.image = UIImage(systemName: showsPlayIcon ? "play.circle.fill" : "arrow.up.right.square")
      }
      guard let text, let lineFrame = layout.playLineFrame else {
        playBadge?.isHidden = true
        playLine?.isHidden = true
        return
      }

      let line = playLine ?? PlayLine()
      if playLine == nil {
        playLine = line
        addSubview(line)
      }
      line.isHidden = false
      line.frame = lineFrame
      line.apply(text, typography: typography)

      guard let thumbFrame = layout.thumbnailFrame else {
        playBadge?.isHidden = true
        return
      }
      let badge = playBadge ?? FeedPostPlayBadge(frame: .zero)
      if playBadge == nil {
        playBadge = badge
        thumbnailContainer.insertSubview(badge, aboveSubview: thumbnailImageView)
      }
      badge.isHidden = false
      badge.frame = FeedPostPlayBadge.frame(inThumbnail: CGRect(origin: .zero, size: thumbFrame.size))
      badge.apply(font: typography.playBadge, colors: colors)
    }

  func prepareForReuse() {
    if let task {
      task.cancel()
      self.task = nil
    }
    requestToken &+= 1
    currentURL = nil
    currentLayout = nil
    onOpenLink = nil
      onPlay = nil
    linkPreviewBrowser = nil
    a11yTitle = nil
    a11yDescription = nil
    a11yAuthority = nil
      a11yPlay = nil
    cachedAccessibilityLabel = nil
  }

  /// Releases decoded thumbnail references for an unconfigured reused cell (`clearContent()`).
  func clearImages() {
    if thumbnailImageView.image != nil {
      thumbnailImageView.image = nil
    }
  }

  private func applyBorderColor() {
    layer.borderColor = currentColors.cardBorder.resolvedColor(with: traitCollection).cgColor
  }

  private func layoutAuthorityPill(
    in containerBounds: CGRect, authority: String, typography: FeedRowTypography
  ) {
    let inset = Space.xs
    let padH = Space.sm
    let padV = Space.xs
    let maxLabelWidth = max(0, containerBounds.width - inset * 2 - padH * 2)
    let measuredW = typography.singleLineCaptionWidth(authority)
    let labelW = min(maxLabelWidth, measuredW)
    let labelH = ceil(typography.caption.lineHeight)
    let pillW = labelW + padH * 2
    let pillH = labelH + padV * 2
    let pillFrame = CGRect(
      x: inset,
      y: max(inset, containerBounds.height - inset - pillH),
      width: pillW,
      height: pillH
    )
    if thumbAuthorityPill.frame != pillFrame {
      thumbAuthorityPill.frame = pillFrame
    }
    let labelFrame = CGRect(x: padH, y: padV, width: labelW, height: labelH)
    if thumbAuthorityLabel.frame != labelFrame {
      thumbAuthorityLabel.frame = labelFrame
    }
  }

  @objc private func cardTapped() {
      _ = activate()
  }

  override func accessibilityActivate() -> Bool {
      activate()
    }

    private func activate() -> Bool {
      if opensInHostedRow, let onPlay {
        onPlay()
        return true
      }
    guard let currentURL, let onOpenLink else { return false }
    onOpenLink(currentURL)
    return true
  }
}

  // MARK: - Play Line

  /// "Play on YouTube" with its icon, under a playable link's title and description.
  private final class PlayLine: UIView {
    private let iconView = UIImageView()
    private let label = UILabel()
    private var iconFont: UIFont?

    init() {
      super.init(frame: .zero)
      isUserInteractionEnabled = false
      label.numberOfLines = 0
      addSubview(iconView)
      addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func apply(_ text: NSAttributedString, typography: FeedRowTypography) {
      if iconFont !== typography.playIcon {
        iconFont = typography.playIcon
        iconView.image = NativeRowSymbolCache.image(
          systemName: "play.circle.fill", font: typography.playIcon, scale: .small)
      }
      if text.length > 0 {
        iconView.tintColor = text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor
      }
      if label.attributedText !== text { label.attributedText = text }

      let icon = typography.playIconSize
      iconView.frame = CGRect(x: 0, y: (bounds.height - icon.height) / 2, width: icon.width, height: icon.height)
      let labelX = icon.width + FeedRowMetrics.externalPlayIconSpacing
      let labelWidth = max(0, bounds.width - labelX)
      let textHeight = label.sizeThatFits(CGSize(width: labelWidth, height: .greatestFiniteMagnitude)).height
      let textFrame = CGRect(
        x: labelX, y: (bounds.height - textHeight) / 2, width: labelWidth, height: textHeight)
      label.frame = typography.captionLine?.labelFrame(textFrame: textFrame) ?? textFrame
    }
  }
#endif
