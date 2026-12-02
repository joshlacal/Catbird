#if os(iOS)
import Nuke
import UIKit

// MARK: - Feed Post External Embed View

/// Pure UIKit web link preview card for native feed rows.
/// Mirrors `ExternalEmbedView.linkCardContent()` with `.catbirdCard(.embed)` surface & border
/// tokens, synchronous frame-0 Nuke thumbnail hits, precomputed title/description/authority
/// frames, and tap-to-open-URL routing.
final class FeedPostExternalEmbedView: UIView, UIContextMenuInteractionDelegate {
  private let thumbnailContainer = UIView()
  private let thumbnailImageView = UIImageView()
  private let thumbAuthorityPill = UIView()
  private let thumbAuthorityLabel = UILabel()
  private let noThumbIconView = UIImageView(image: UIImage(systemName: "arrow.up.right.square"))
  private let noThumbAuthorityLabel = UILabel()
  private let titleLabel = UILabel()
  private let descriptionLabel = UILabel()

  private var task: ImageTask?
  private var requestToken = 0
  private var currentURL: URL?
  private var currentLayout: FeedRowEmbedLayout.ExternalLayout?
  private var currentColors: NativeFeedRowCardColors = .fallback
  private var cardCornerRadius: Radius = .md
  private var titleLinePlacement: AppLineHeightPlacement?
  private var descriptionLinePlacement: AppLineHeightPlacement?
  private var captionLinePlacement: AppLineHeightPlacement?
  private var a11yTitle: String?
  private var a11yDescription: String?
  private var a11yAuthority: String?
  private var cachedAccessibilityLabel: String?

  var onOpenLink: ((URL) -> Void)?

  var thumbnailImageForTesting: UIImage? { thumbnailImageView.image }
  var titleLabelForTesting: UILabel { titleLabel }
  var descriptionLabelForTesting: UILabel { descriptionLabel }
  var thumbnailContainerForTesting: UIView { thumbnailContainer }
  var authorityPillForTesting: UIView { thumbAuthorityPill }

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
    addInteraction(UIContextMenuInteraction(delegate: self))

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
    currentLayout = layout
    currentColors = colors
    titleLinePlacement = typography.nameLine
    descriptionLinePlacement = typography.subheadlineLine
    captionLinePlacement = typography.captionLine

    backgroundColor = colors.cardSurface
    layer.borderWidth = colors.cardBorderWidth
    applyBorderColor()

    task?.cancel()
    task = nil
    requestToken &+= 1
    let token = requestToken

    if let thumbFrame = layout.thumbnailFrame, let thumbURL = content.thumbURL {
      if thumbnailContainer.isHidden { thumbnailContainer.isHidden = false }
      if !noThumbIconView.isHidden { noThumbIconView.isHidden = true }
      if !noThumbAuthorityLabel.isHidden { noThumbAuthorityLabel.isHidden = true }

      thumbnailContainer.frame = thumbFrame
      thumbnailImageView.frame = thumbnailContainer.bounds
      thumbnailContainer.backgroundColor = colors.mediaPlaceholder
      thumbAuthorityPill.backgroundColor = colors.mediaBadgeBackground
      if thumbAuthorityLabel.font !== typography.caption {
        thumbAuthorityLabel.font = typography.caption
      }
      thumbAuthorityLabel.textColor = colors.mediaBadgeForeground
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
        noThumbIconView.tintColor = colors.metadata
        noThumbIconView.frame = iconFrame
        noThumbAuthorityLabel.attributedText = content.authorityAttributedText
        noThumbAuthorityLabel.frame = captionLinePlacement?.labelFrame(textFrame: authFrame) ?? authFrame
      } else {
        if !noThumbIconView.isHidden { noThumbIconView.isHidden = true }
        if !noThumbAuthorityLabel.isHidden { noThumbAuthorityLabel.isHidden = true }
      }
    }

    if let titleFrame = layout.titleFrame, let titleAttr = content.titleAttributedText {
      titleLabel.attributedText = titleAttr
      titleLabel.frame = titleLinePlacement?.labelFrame(textFrame: titleFrame) ?? titleFrame
      if titleLabel.isHidden { titleLabel.isHidden = false }
    } else if !titleLabel.isHidden {
      titleLabel.isHidden = true
    }

    if let descFrame = layout.descriptionFrame, let descAttr = content.descriptionAttributedText {
      descriptionLabel.attributedText = descAttr
      descriptionLabel.frame = descriptionLinePlacement?.labelFrame(textFrame: descFrame) ?? descFrame
      if descriptionLabel.isHidden { descriptionLabel.isHidden = false }
    } else if !descriptionLabel.isHidden {
      descriptionLabel.isHidden = true
    }

    a11yTitle = content.title
    a11yDescription = content.description
    a11yAuthority = content.authority
    cachedAccessibilityLabel = nil
  }

  func prepareForReuse() {
    task?.cancel()
    task = nil
    requestToken &+= 1
    currentURL = nil
    currentLayout = nil
    onOpenLink = nil
    thumbnailImageView.image = nil
    a11yTitle = nil
    a11yDescription = nil
    a11yAuthority = nil
    cachedAccessibilityLabel = nil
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
    thumbAuthorityPill.frame = CGRect(
      x: inset,
      y: max(inset, containerBounds.height - inset - pillH),
      width: pillW,
      height: pillH
    )
    thumbAuthorityLabel.frame = CGRect(x: padH, y: padV, width: labelW, height: labelH)
  }

  func contextMenuInteraction(
    _ interaction: UIContextMenuInteraction,
    configurationForMenuAtLocation location: CGPoint
  ) -> UIContextMenuConfiguration? {
    guard let url = currentURL, onOpenLink != nil,
      url.scheme == "https" || url.scheme == "http"
    else { return nil }

    return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
      UIMenu(children: [
        UIAction(title: String(localized: "Open Link"), image: UIImage(systemName: "arrow.up.right.square")) { _ in
          guard let self, self.currentURL == url else { return }
          self.onOpenLink?(url)
        },
        UIAction(title: String(localized: "Copy Link"), image: UIImage(systemName: "doc.on.doc")) { _ in
          PlatformApplication.copyToClipboard(url)
        },
        UIAction(title: String(localized: "Share…"), image: UIImage(systemName: "square.and.arrow.up")) { _ in
          guard let self, self.currentURL == url else { return }
          PlatformApplication.presentSharing(items: [url], from: self)
        }
      ])
    }
  }

  @objc private func cardTapped() {
    guard let currentURL else { return }
    onOpenLink?(currentURL)
  }

  override func accessibilityActivate() -> Bool {
    guard let currentURL, let onOpenLink else { return false }
    onOpenLink(currentURL)
    return true
  }
}
#endif
