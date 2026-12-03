#if os(iOS)
import UIKit

/// Takes the composer's place when this conversation cannot send at all, so the
/// bottom of the chat keeps its shape and says why in plain language.
final class ChatComposerStateBar: UIView {
  private let glassView = ChatComposerGlass.makeView()
  private let iconView = UIImageView()
  private let label = UILabel()
  private let fontManager: FontManager

  init(fontManager: FontManager) {
    self.fontManager = fontManager
    super.init(frame: .zero)
    setUp()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  var reason: String = "" {
    didSet {
      label.text = reason
      accessibilityLabel = reason
    }
  }

  var systemImage: String = "lock.fill" {
    didSet { iconView.image = UIImage(systemName: systemImage) }
  }

  private func setUp() {
    translatesAutoresizingMaskIntoConstraints = false
    isAccessibilityElement = true
    accessibilityTraits = .staticText
    addSubview(glassView)

    iconView.translatesAutoresizingMaskIntoConstraints = false
    iconView.tintColor = .secondaryLabel
    iconView.contentMode = .scaleAspectFit
    iconView.image = UIImage(systemName: systemImage)
    iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(textStyle: .subheadline)
    iconView.setContentHuggingPriority(.required, for: .horizontal)

    label.translatesAutoresizingMaskIntoConstraints = false
    label.textColor = .secondaryLabel
    label.numberOfLines = 0
    label.adjustsFontForContentSizeCategory = true

    let stack = UIStackView(arrangedSubviews: [iconView, label])
    stack.axis = .horizontal
    stack.alignment = .center
    stack.spacing = Space.sm
    stack.translatesAutoresizingMaskIntoConstraints = false
    glassView.contentView.addSubview(stack)

    NSLayoutConstraint.activate([
      glassView.topAnchor.constraint(equalTo: topAnchor, constant: Space.xs),
      glassView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Space.md),
      glassView.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Space.md),
      glassView.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Space.xs),
      glassView.heightAnchor.constraint(greaterThanOrEqualToConstant: ControlHeight.minHitTarget),
      stack.centerXAnchor.constraint(equalTo: glassView.contentView.centerXAnchor),
      stack.leadingAnchor.constraint(greaterThanOrEqualTo: glassView.contentView.leadingAnchor, constant: Space.lg),
      stack.topAnchor.constraint(equalTo: glassView.contentView.topAnchor, constant: Space.sm),
      stack.bottomAnchor.constraint(equalTo: glassView.contentView.bottomAnchor, constant: -Space.sm)
    ])
    applyFonts()
    registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (bar: Self, _) in
      bar.applyFonts()
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    ChatComposerGlass.applyCornerRadius(to: glassView)
  }

  private func applyFonts() {
    traitCollection.performAsCurrent {
      label.font = AppUIFont.font(
        fontManager, size: Typography.Size.subheadline, weight: .regular, textStyle: .subheadline)
    }
  }
}
#endif
