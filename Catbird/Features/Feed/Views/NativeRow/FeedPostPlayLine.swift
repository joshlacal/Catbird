#if os(iOS)
  import UIKit

  /// "Play on YouTube" with its icon, under a playable link's title and description.
  @MainActor
  final class FeedPostPlayLine: UIView {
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
