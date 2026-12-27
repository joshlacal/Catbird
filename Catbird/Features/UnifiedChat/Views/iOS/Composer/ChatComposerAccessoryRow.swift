#if os(iOS)
  import UIKit

  /// One row above the composer's text: the staged attachment, the message being
  /// replied to, or the message being edited. Every row has the same leading edge
  /// as the typed text and a dismiss control with a 44pt hit area.
  final class ChatComposerAccessoryRow: UIView {
    struct Content: Equatable {
      var systemImage: String
      var title: String
      var subtitle: String?
      var thumbnail: UIImage?
      var dismissLabel: String
      var isError: Bool = false
    }

    var onDismiss: (() -> Void)?

    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let subtitleLabel = UILabel()
    private let dismissButton = ChatComposerHitButton(type: .system)
    private let fontManager: FontManager
    private var content: Content?

    init(fontManager: FontManager) {
      self.fontManager = fontManager
      super.init(frame: .zero)
      setUp()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func setUp() {
      translatesAutoresizingMaskIntoConstraints = false
      backgroundColor = .tertiarySystemFill
      applyCatbirdCornerRadius(.md)
      clipsToBounds = true

      iconView.translatesAutoresizingMaskIntoConstraints = false
      iconView.contentMode = .scaleAspectFill
      iconView.tintColor = .tintColor
      iconView.clipsToBounds = true
      iconView.applyCatbirdCornerRadius(.xs)
      iconView.isAccessibilityElement = false

      titleLabel.textColor = .label
      titleLabel.adjustsFontForContentSizeCategory = true
      titleLabel.numberOfLines = 1
      subtitleLabel.textColor = .secondaryLabel
      subtitleLabel.adjustsFontForContentSizeCategory = true
      subtitleLabel.numberOfLines = 2

      let textStack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
      textStack.axis = .vertical
      textStack.spacing = Space.hairline
      textStack.translatesAutoresizingMaskIntoConstraints = false

      var config = UIButton.Configuration.plain()
      config.image = UIImage(systemName: "xmark.circle.fill")
      config.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: IconSize.md)
      config.baseForegroundColor = .secondaryLabel
      config.contentInsets = .zero
      dismissButton.configuration = config
      dismissButton.translatesAutoresizingMaskIntoConstraints = false
      dismissButton.addTarget(self, action: #selector(dismissTapped), for: .touchUpInside)

      addSubview(iconView)
      addSubview(textStack)
      addSubview(dismissButton)

      NSLayoutConstraint.activate([
        iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Space.sm),
        iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
        iconView.widthAnchor.constraint(equalToConstant: AvatarSize.xs),
        iconView.heightAnchor.constraint(equalToConstant: AvatarSize.xs),

        textStack.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: Space.sm),
        textStack.topAnchor.constraint(equalTo: topAnchor, constant: Space.sm),
        textStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Space.sm),
        textStack.trailingAnchor.constraint(lessThanOrEqualTo: dismissButton.leadingAnchor),

        dismissButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Space.xs),
        dismissButton.centerYAnchor.constraint(equalTo: centerYAnchor),
        dismissButton.widthAnchor.constraint(equalToConstant: ControlHeight.sm),
        dismissButton.heightAnchor.constraint(equalToConstant: ControlHeight.sm),
        heightAnchor.constraint(greaterThanOrEqualToConstant: ControlHeight.md)
      ])
      ChatComposerTypography.install(on: self, using: fontManager) { $0.applyFonts() }
    }

    @discardableResult
    func configure(_ content: Content) -> Bool {
      guard content != self.content else { return false }
      self.content = content
      let dangerColor = UIColor(CatbirdSRGBColor.semanticDangerColor)
      if let thumbnail = content.thumbnail {
        iconView.image = thumbnail
        iconView.contentMode = .scaleAspectFill
      } else {
        iconView.image = UIImage(systemName: content.systemImage)
        iconView.contentMode = .scaleAspectFit
      }
      iconView.tintColor = content.isError ? dangerColor : .tintColor
      titleLabel.text = content.title
      titleLabel.textColor = content.isError ? dangerColor : .label
      subtitleLabel.text = content.subtitle
      subtitleLabel.textColor = content.isError ? dangerColor : .secondaryLabel
      subtitleLabel.isHidden = content.subtitle?.isEmpty ?? true
      dismissButton.accessibilityLabel = content.dismissLabel
      isAccessibilityElement = false
      titleLabel.accessibilityLabel = content.title
      return true
    }

    private func applyFonts() {
      traitCollection.performAsCurrent {
        titleLabel.font = AppUIFont.font(
          fontManager, size: Typography.Size.footnote, weight: .semibold, textStyle: .footnote)
        subtitleLabel.font = AppUIFont.font(
          fontManager, size: Typography.Size.footnote, weight: .regular, textStyle: .footnote)
      }
    }

    @objc private func dismissTapped() {
      onDismiss?()
    }
  }

  /// A button whose touch area extends to `ControlHeight.minHitTarget` around a
  /// smaller visual, so compact composer controls stay comfortably tappable.
  class ChatComposerHitButton: UIButton {
    /// The bounds widened to at least `ControlHeight.minHitTarget` on each axis.
    private var hitBounds: CGRect {
      let horizontal = max(0, (ControlHeight.minHitTarget - bounds.width) / 2)
      let vertical = max(0, (ControlHeight.minHitTarget - bounds.height) / 2)
      return bounds.insetBy(dx: -horizontal, dy: -vertical)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
      hitBounds.contains(point)
    }

    /// VoiceOver and UI automation see the same widened target that touches use.
    override var accessibilityFrame: CGRect {
      get { UIAccessibility.convertToScreenCoordinates(hitBounds, in: self) }
      set { super.accessibilityFrame = newValue }
    }

    /// The visible, enabled hit button under `root` whose widened area holds
    /// `point` (in `root`'s coordinates). Hidden, faded-out and disabled
    /// subtrees are skipped, as UIKit's own hit testing skips them.
    static func widenedTarget(at point: CGPoint, in root: UIView, with event: UIEvent?) -> ChatComposerHitButton? {
      var pending: [UIView] = [root]
      while let view = pending.popLast() {
        guard !view.isHidden, view.alpha > 0.01, view.isUserInteractionEnabled else { continue }
        if let button = view as? ChatComposerHitButton {
          if button.isEnabled, button.point(inside: root.convert(point, to: button), with: event) { return button }
          continue
        }
        pending.append(contentsOf: view.subviews)
      }
      return nil
    }
  }
#endif
