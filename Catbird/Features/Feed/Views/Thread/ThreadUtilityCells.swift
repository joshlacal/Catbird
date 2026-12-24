#if os(iOS)
import UIKit

// MARK: - Utility Cell Types
final class LoadMoreCell: UICollectionViewCell {
  private let activityIndicator = UIActivityIndicatorView(style: .medium)
  private let label = UILabel()
  private var isCurrentlyLoading = false

  override init(frame: CGRect) {
    super.init(frame: frame)
    setupViews()
    // Disable implicit layer animations on this cell
    let noAnim: [String: CAAction] = [
      "bounds": NSNull(),
      "position": NSNull(),
      "frame": NSNull(),
      "contents": NSNull(),
      "onOrderIn": NSNull(),
      "onOrderOut": NSNull()
    ]
    layer.actions = noAnim
    contentView.layer.actions = noAnim
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  private func setupViews() {
    // Background color will be set when we have access to appState
    
    // Make the entire cell invisible to VoiceOver
    isAccessibilityElement = false
    contentView.isAccessibilityElement = false
    contentView.accessibilityElementsHidden = true
    
    activityIndicator.translatesAutoresizingMaskIntoConstraints = false
    activityIndicator.isAccessibilityElement = false
    
    label.translatesAutoresizingMaskIntoConstraints = false
    label.text = String(localized: "Loading earlier posts…", comment: "Status indicator shown while loading older posts in a thread")
    label.isHidden = true
      label.numberOfLines = 0
      label.textAlignment = .center
      label.textColor = .secondaryLabel
    label.isAccessibilityElement = false
    
    let stackView = UIStackView(arrangedSubviews: [activityIndicator, label])
    stackView.translatesAutoresizingMaskIntoConstraints = false
    stackView.axis = .horizontal
      stackView.spacing = Space.sm
    stackView.alignment = .center
    stackView.isAccessibilityElement = false
    
    contentView.addSubview(stackView)
    
    NSLayoutConstraint.activate([
      stackView.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
      stackView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
        stackView.leadingAnchor.constraint(greaterThanOrEqualTo: contentView.leadingAnchor, constant: Space.sm),
        stackView.topAnchor.constraint(equalTo: contentView.topAnchor, constant: Space.sm),
        stackView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -Space.sm)
    ])
  }

    func configure(isLoading: Bool, fontManager: FontManager, traits: UITraitCollection? = nil) {
      // The reader can change their text settings during the same request.
      if isLoading {
        let activeTraits = traits ?? traitCollection
        let boldText = activeTraits.legibilityWeight == .bold || fontManager.effectiveBoldText
        activeTraits.performAsCurrent {
          label.font = AppUIFont.font(
            fontManager, size: Typography.Size.subheadline, weight: .medium, textStyle: .subheadline,
            boldText: boldText)
        }
      }
    guard isLoading != isCurrentlyLoading else { return }

    isCurrentlyLoading = isLoading

    if isLoading {
      activityIndicator.startAnimating()
      label.isHidden = false
    } else {
      activityIndicator.stopAnimating()
      label.isHidden = true
    }
  }

  override func prepareForReuse() {
    super.prepareForReuse()
    activityIndicator.stopAnimating()
    isCurrentlyLoading = false
    label.isHidden = true
  }
}

final class SpacerCell: UICollectionViewCell {
  override init(frame: CGRect) {
    super.init(frame: frame)
    // This cell doesn't need special background handling
    // Disable implicit layer animations on this cell
    let noAnim: [String: CAAction] = [
      "bounds": NSNull(),
      "position": NSNull(),
      "frame": NSNull(),
      "contents": NSNull(),
      "onOrderIn": NSNull(),
      "onOrderOut": NSNull()
    ]
    layer.actions = noAnim
    contentView.layer.actions = noAnim
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }
}
#endif
