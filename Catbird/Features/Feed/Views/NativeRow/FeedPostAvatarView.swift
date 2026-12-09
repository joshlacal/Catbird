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
final class FeedPostAvatarView: UIView {
  private let imageView = UIImageView()
  private var placeholderGlyph: UIImageView?
  private var task: ImageTask?
  private var lastLaidOutSize: CGSize = .zero
  private(set) var currentRequestToken = 0
  private var deferredAccessibilityName: String?
  private var cachedAccessibilityLabel: String?
  var onTap: (() -> Void)?

  override var accessibilityLabel: String? {
    get {
      if let cachedAccessibilityLabel { return cachedAccessibilityLabel }
      guard let name = deferredAccessibilityName else { return super.accessibilityLabel }
      let resolved = String(
        localized: "\(name), view profile",
        comment: "VoiceOver label for a post author's avatar button — variable is the author's display name or handle."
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

  /// The loaded avatar; `nil` while loading, after a failed load, and for authors without one.
  var displayedImage: UIImage? { imageView.image }
  var isShowingPlaceholderGlyph: Bool { placeholderGlyph?.isHidden == false }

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

  override func layoutSubviews() {
    super.layoutSubviews()
    guard bounds.size != lastLaidOutSize else { return }
    lastLaidOutSize = bounds.size
    imageView.frame = bounds
    imageView.layer.cornerRadius = bounds.width / 2
    if let placeholderGlyph {
      placeholderGlyph.frame = bounds
    }
  }

  // MARK: - Loading

  func configure(
    url: URL?,
    pointSize: CGFloat,
    scale: CGFloat,
    accessibilityName: String,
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
      if imageView.image != nil { imageView.image = nil }
      if imageView.backgroundColor !== UIColor.clear { imageView.backgroundColor = .clear }
      let glyph = ensurePlaceholderGlyph()
      if glyph.frame != bounds { glyph.frame = bounds }
      if glyph.isHidden { glyph.isHidden = false }
      return
    }
    if let placeholderGlyph, !placeholderGlyph.isHidden { placeholderGlyph.isHidden = true }
    let pipeline = ImageLoadingManager.shared.pipeline
    if let cached = pipeline.cache[request]?.image {
      if imageView.backgroundColor !== Self.loadingBackground {
        imageView.backgroundColor = Self.loadingBackground
      }
      if imageView.image !== cached {
        imageView.image = cached
      }
      return
    }
    if imageView.backgroundColor !== Self.loadingBackground {
      imageView.backgroundColor = Self.loadingBackground
    }
    if imageView.image != nil { imageView.image = nil }
    task = pipeline.loadImage(with: request) { [weak self] result in
      guard case .success(let response) = result else { return }
      self?.deliver(response.image, forToken: token)
    }
  }

  /// Applies an image only if it belongs to the post this view currently shows.
  func deliver(_ image: UIImage, forToken token: Int) {
    guard token == currentRequestToken else { return }
    imageView.image = image
  }

  func prepareForReuse() {
    resetImage()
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
    if let placeholderGlyph, !placeholderGlyph.isHidden {
      placeholderGlyph.isHidden = true
    }
  }

  // MARK: - Interaction

  @objc private func tapped() { onTap?() }

  override func accessibilityActivate() -> Bool {
    guard let onTap else { return false }
    onTap()
    return true
  }
}
#endif
