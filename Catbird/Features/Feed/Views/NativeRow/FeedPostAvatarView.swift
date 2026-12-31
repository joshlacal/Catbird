#if os(iOS)
  import Nuke
  import UIKit

  // MARK: - Feed Post Avatar View

  /// The circular author avatar of a native feed row. Callers pass `url: nil` for authors whose
  /// avatar moderation conceals, so a concealed avatar is never requested.
  ///
  /// A resized avatar already in Nuke's memory cache is painted by `configure` itself, so the
  /// first frame is the final image. Otherwise the request completes later, and the request token
  /// drops any result that no longer belongs to the post this view shows.
  ///
  /// An author without a photo, or whose photo fails to load, gets the same initial and color as
  /// `CatbirdAvatarFallback` draws on the SwiftUI screens.
  final class FeedPostAvatarView: UIView {
    /// Whose avatar this is, for the initial that stands in for a missing photo.
    struct Identity {
      let did: String?
      let displayName: String?
      let handle: String?
      /// The user's own font. The initial is drawn at a size that fits the disc.
      let font: UIFont
    }

    private let imageView = UIImageView()
    private var placeholderGlyph: UIImageView?
    private var initialLabel: UILabel?
    private var identity: Identity?
    private var pointSize: CGFloat = 0
    private var task: ImageTask?
    private var lastLaidOutSize: CGSize = .zero
    private(set) var currentRequestToken = 0
    private var deferredAccessibilityName: String?
    private var cachedAccessibilityLabel: String?
    var onTap: (() -> Void)?
    /// The ring around a live author's avatar.
    private var liveRing: CAShapeLayer?

    /// Whether the author is live, which puts a red ring inside the avatar's edge.
    var showsLiveRing = false {
      didSet {
        guard showsLiveRing != oldValue else { return }
        if showsLiveRing, liveRing == nil {
          let ring = CAShapeLayer()
          ring.fillColor = nil
          ring.strokeColor = UIColor(CatbirdSRGBColor.semanticDangerColor).cgColor
          ring.lineWidth = Space.hairline
          ring.zPosition = 1
          layer.addSublayer(ring)
          liveRing = ring
          layoutLiveRing()
        }
        liveRing?.isHidden = !showsLiveRing
      }
    }

    override var accessibilityLabel: String? {
      get {
        if let cachedAccessibilityLabel { return cachedAccessibilityLabel }
        guard let name = deferredAccessibilityName else { return super.accessibilityLabel }
        let resolved = String(
          localized: "\(name), view profile",
          comment:
            "VoiceOver label for a post author's avatar button — variable is the author's display name or handle."
        )
        cachedAccessibilityLabel = resolved
        return resolved
      }
      set {
        deferredAccessibilityName = nil
        cachedAccessibilityLabel = newValue
        super.accessibilityLabel = newValue
      }
    }

    // The loaded avatar; `nil` while loading, after a failed load, and for authors without one.
    // periphery:ignore - verified by FeedPostAvatarViewTests.
    var displayedImage: UIImage? { imageView.image }
    // periphery:ignore - verified by FeedPostAvatarViewTests.
    var isShowingPlaceholderGlyph: Bool { placeholderGlyph?.isHidden == false }
    // The initial standing in for a photo; `nil` while one is shown or loading.
    // periphery:ignore - verified by FeedPostAvatarViewTests.
    var displayedInitial: String? { initialLabel?.isHidden == false ? initialLabel?.text : nil }
    // periphery:ignore - verified by FeedPostAvatarViewTests.
    var discColor: UIColor? { imageView.backgroundColor }

    private static let loadingBackground = UIColor.systemGray.withAlphaComponent(0.2)

    override init(frame: CGRect) {
      super.init(frame: frame)
      imageView.contentMode = .scaleAspectFill
      imageView.clipsToBounds = true
      imageView.layer.cornerCurve = .continuous
      imageView.backgroundColor = Self.loadingBackground
      addSubview(imageView)
      isAccessibilityElement = true
      accessibilityTraits = .button
      addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func ensurePlaceholderGlyph() -> UIImageView {
      if let placeholderGlyph { return placeholderGlyph }
      let view = UIImageView(image: UIImage(systemName: "person.crop.circle"))
      view.contentMode = .scaleAspectFit
      view.tintColor = .systemGray
      view.frame = bounds
      addSubview(view)
      placeholderGlyph = view
      return view
    }

    private func ensureInitialLabel() -> UILabel {
      if let initialLabel { return initialLabel }
      let label = UILabel(frame: bounds)
      label.textAlignment = .center
      label.adjustsFontSizeToFitWidth = true
      label.minimumScaleFactor = 0.7
      label.isAccessibilityElement = false
      addSubview(label)
      initialLabel = label
      return label
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      guard bounds.size != lastLaidOutSize else { return }
      lastLaidOutSize = bounds.size
      imageView.frame = bounds
      imageView.layer.cornerRadius = bounds.width / 2
      if let placeholderGlyph {
        placeholderGlyph.frame = bounds
      }
      if let initialLabel {
        initialLabel.frame = bounds
      }
      layoutLiveRing()
    }

    // MARK: - Loading

    func configure(
      url: URL?,
      pointSize: CGFloat,
      scale: CGFloat,
      accessibilityName: String,
      identity: Identity? = nil,
      precomputedAccessibilityLabel: String? = nil,
      precomputedRequest: ImageRequest? = nil,
      precomputedScale: CGFloat = 0
    ) {
      if let precomputedAccessibilityLabel {
        deferredAccessibilityName = nil
        cachedAccessibilityLabel = precomputedAccessibilityLabel
      } else {
        deferredAccessibilityName = accessibilityName
        cachedAccessibilityLabel = nil
      }
      self.identity = identity
      self.pointSize = pointSize
      if let task {
        task.cancel()
        self.task = nil
      }
      currentRequestToken &+= 1
      let token = currentRequestToken
      let request: ImageRequest?
      if let precomputedRequest, url != nil, precomputedScale == 0 || precomputedScale == max(scale, 1) {
        request = precomputedRequest
      } else {
        request = ImageRequestFactory.avatar(url, pointSize: pointSize, scale: scale)
      }
      guard let request else {
        showFallback()
        return
      }
      hideFallback()
      if imageView.backgroundColor !== Self.loadingBackground {
        imageView.backgroundColor = Self.loadingBackground
      }
      let pipeline = ImageLoadingManager.shared.pipeline
      if let cached = pipeline.cache[request]?.image {
        if imageView.image !== cached {
          imageView.image = cached
        }
        return
      }
      if imageView.image != nil { imageView.image = nil }
      task = pipeline.loadImage(with: request) { [weak self] result in
        switch result {
        case .success(let response): self?.deliver(response.image, forToken: token)
        case .failure: self?.failLoading(forToken: token)
        }
      }
    }

    /// Shows the neutral avatar that stands in for one moderation hides, as `ModeratedAvatarPlaceholder`
    /// does. Nothing is requested.
    func showConcealed(disc: UIColor, accessibilityLabel label: String) {
      task?.cancel()
      task = nil
      currentRequestToken &+= 1
      deferredAccessibilityName = nil
      cachedAccessibilityLabel = label
      identity = nil
      showFallback()
      imageView.backgroundColor = disc
      placeholderGlyph?.image = UIImage(systemName: "person.crop.circle.fill")
      placeholderGlyph?.tintColor = .tertiaryLabel
    }

    /// Applies an image only if it belongs to the post this view currently shows.
    func deliver(_ image: UIImage, forToken token: Int) {
      guard token == currentRequestToken else { return }
      imageView.image = image
    }

    /// Replaces the loading disc once the photo is known not to come.
    func failLoading(forToken token: Int) {
      guard token == currentRequestToken else { return }
      showFallback()
    }

    // MARK: - Fallback

    private func showFallback() {
      if imageView.image != nil { imageView.image = nil }
      guard let identity,
        let initial = CatbirdAvatar.fallbackInitial(displayName: identity.displayName, handle: identity.handle)
      else {
        if imageView.backgroundColor !== UIColor.clear { imageView.backgroundColor = .clear }
        if let initialLabel, !initialLabel.isHidden { initialLabel.isHidden = true }
        let glyph = ensurePlaceholderGlyph()
        glyph.image = UIImage(systemName: "person.crop.circle")
        glyph.tintColor = .systemGray
        if glyph.frame != bounds { glyph.frame = bounds }
        if glyph.isHidden { glyph.isHidden = false }
        return
      }
      if let placeholderGlyph, !placeholderGlyph.isHidden { placeholderGlyph.isHidden = true }
      let colors = CatbirdAvatar.fallbackUIColors(
        seed: CatbirdAvatar.fallbackSeed(
          did: identity.did, displayName: identity.displayName, handle: identity.handle))
      imageView.backgroundColor = colors.disc
      let label = ensureInitialLabel()
      label.text = initial
      label.textColor = colors.letter
      label.font = identity.font.withSize(max(11, pointSize * 0.44))
      if label.frame != bounds { label.frame = bounds }
      if label.isHidden { label.isHidden = false }
    }

    private func hideFallback() {
      if let placeholderGlyph, !placeholderGlyph.isHidden { placeholderGlyph.isHidden = true }
      if let initialLabel, !initialLabel.isHidden { initialLabel.isHidden = true }
    }

    func prepareForReuse() {
      resetImage()
      identity = nil
      onTap = nil
      deferredAccessibilityName = nil
      cachedAccessibilityLabel = nil
    }

    /// Lightweight reuse reset for `NativeFeedPostCell` / `FeedPostParentSectionView` /
    /// `FeedPostQuoteCardView`: cancels in-flight Nuke loads, invalidates the request token, and
    /// drops closures without clearing `imageView.image = nil` (which triggers a redundant
    /// `CALayer.contents` + `invalidateIntrinsicContentSize` cycle right before `configure` sets the
    /// cached image). On a cache miss or `url == nil`, `configure` clears `imageView.image = nil`
    /// synchronously before starting an async load so stale avatars never flash.
    func prepareForCellReuse() {
      if let task {
        task.cancel()
        self.task = nil
      }
      currentRequestToken &+= 1
      onTap = nil
      showsLiveRing = false
      deferredAccessibilityName = nil
      cachedAccessibilityLabel = nil
    }

    /// Cancels the in-flight request, invalidates its token and returns to the loading state.
    private func resetImage() {
      if let task {
        task.cancel()
        self.task = nil
      }
      currentRequestToken &+= 1
      if imageView.image != nil {
        imageView.image = nil
      }
      if imageView.backgroundColor !== Self.loadingBackground {
        imageView.backgroundColor = Self.loadingBackground
      }
      hideFallback()
    }

    // MARK: - Interaction

    @objc private func tapped() { onTap?() }

    override func accessibilityActivate() -> Bool {
      guard let onTap else { return false }
      onTap()
      return true
    }
  }

  extension FeedPostAvatarView {
    private func layoutLiveRing() {
      guard let liveRing else { return }
      liveRing.frame = bounds
      let inset = liveRing.lineWidth / 2
      liveRing.path = UIBezierPath(ovalIn: bounds.insetBy(dx: inset, dy: inset)).cgPath
    }
  }
#endif
