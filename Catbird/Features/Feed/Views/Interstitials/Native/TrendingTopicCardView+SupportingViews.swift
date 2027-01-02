#if os(iOS)
  import Nuke
  import UIKit

  // MARK: - Topic Images

  /// Resolves topic preview images the way `TrendingTopicImage` does: only the current moderated
  /// request, memory-retained stills first, and loaded stills retained for the account.
  @MainActor
  struct TrendingTopicImages {
    let appState: AppState
    let displayScale: CGFloat
    var allowsImageLoading = true

    var isSuspended: Bool { appState.isAccountSwitchSuspended }

    func mediaRequest(_ url: URL) -> ImageRequest {
      TrendingTopicImageRequests.request(
        url, size: TrendingTopicImageRequests.cardSize, displayScale: displayScale, priority: .normal)
    }

    func avatarRequest(_ url: URL) -> ImageRequest {
      TrendingTopicImageRequests.avatarRequest(
        url, size: TrendingTopicImageRequests.avatarSize, displayScale: displayScale, priority: .normal)
    }

    func load(_ request: ImageRequest, into slot: TrendingImageSlot) {
      guard !isSuspended else {
        slot.setRequest(nil)
        return
      }
      let store = appState.trendingTopicMediaStore
      let revision = store.revision
      let viewerDID = appState.userDID
      let appState = appState
      slot.setRequest(
        request,
        memoryImage: store.image(for: request),
        allowsImageLoading: allowsImageLoading,
        onLoaded: { image in
          guard !appState.isAccountSwitchSuspended, appState.userDID == viewerDID,
            appState.appSettings.showTrendingTopics, appState.topicPreviewLabelerScopeIsCurrent
          else { return }
          store.retainImage(image, for: request, revision: revision)
        }
      )
    }
  }

  // MARK: - Card Control

  /// Tactile card surface: applies a quiet spring scale while pressed (disabled under Reduce Motion).
  class TrendingCardControl: UIControl {
    static let pressedScale: CGFloat = 0.97

    override var isHighlighted: Bool {
      didSet {
        guard isHighlighted != oldValue else { return }
        let reduceMotion = CatbirdUIMotion.isReduceMotionEnabled
        let targetTransform: CGAffineTransform =
          (isHighlighted && !reduceMotion)
          ? CGAffineTransform(scaleX: Self.pressedScale, y: Self.pressedScale)
          : .identity
        let targetAlpha: CGFloat = (isHighlighted && reduceMotion) ? 0.85 : 1
        CatbirdUIMotion.animate(.instant) { [weak self] in
          self?.transform = targetTransform
          self?.alpha = targetAlpha
        }
      }
    }

    func resetHighlightAppearance() {
      isHighlighted = false
      transform = .identity
      alpha = 1
    }
  }

  // MARK: - Fan Card

  /// One still of the media fan: rounded, with a 2pt background-colored border and a theme-aware shadow.
  final class TrendingFanCardView: UIView {
    let imageView = UIImageView()

    override init(frame: CGRect) {
      super.init(frame: frame)
      let radius = TrendingInterstitialMetrics.mediaCardRadius
      let size = TrendingInterstitialMetrics.mediaCardSize
      imageView.frame = CGRect(origin: .zero, size: size)
      imageView.contentMode = .scaleAspectFill
      imageView.clipsToBounds = true
      imageView.applyCatbirdCornerRadius(radius)
      imageView.layer.borderWidth = 2
      addSubview(imageView)
      layer.shadowOffset = CGSize(width: 0, height: 2)
      layer.shadowRadius = 3
      layer.shadowPath =
        UIBezierPath(
          roundedRect: CGRect(origin: .zero, size: size),
          cornerRadius: radius.value
        ).cgPath
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    func updateShadow(for traits: UITraitCollection, isTrueBlackDarkMode: Bool = false) {
      let isTrueBlack = traits.userInterfaceStyle == .dark && isTrueBlackDarkMode
      if isTrueBlack {
        layer.shadowOpacity = 0
        layer.shadowColor = UIColor.clear.cgColor
      } else {
        layer.shadowColor =
          TrendingInterstitialColors.fanShadowColor(
            for: traits,
            isTrueBlackDarkMode: false
          ).cgColor
        layer.shadowOpacity = traits.userInterfaceStyle == .dark ? 0.3 : 0.15
      }
    }
  }

  // MARK: - Circle Image

  /// A participant avatar: a circle with a 2pt background-colored inner border.
  final class TrendingCircleImageView: UIImageView {
    override init(frame: CGRect) {
      super.init(frame: frame)
      contentMode = .scaleAspectFill
      clipsToBounds = true
      layer.borderWidth = 2
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      applyCatbirdCapsuleRadius()
    }
  }

  // MARK: - Helpers

  extension TrendingTopicCardView {
    func setTheme(ring: UIColor, trueBlack: Bool) {
      ringColor = ring
      isTrueBlackDarkMode = trueBlack
    }

    // periphery:ignore - read by TrendingTopicCardFanTests.
    var fanShadowOpacitiesForTesting: [Float] { fanCards.filter { !$0.isHidden }.map(\.layer.shadowOpacity) }

    // periphery:ignore - read by TrendingTopicCardFanTests.
    var fanFrameForTesting: CGRect { fanView.frame }
  }

  extension NSAttributedString {
    func withColor(_ color: UIColor) -> NSAttributedString {
      let copy = NSMutableAttributedString(attributedString: self)
      copy.addAttribute(.foregroundColor, value: color, range: NSRange(location: 0, length: copy.length))
      return copy
    }
  }
#endif
