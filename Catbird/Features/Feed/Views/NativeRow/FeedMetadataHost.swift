#if os(iOS)
import SwiftUI
import UIKit

/// Hosts only the metadata that uses SwiftUI's optical text scale. UIKit retains the row,
/// media, accessibility actions and hit targets.
@MainActor
final class FeedMetadataHost: UIView {
  private var hostedView: (UIView & UIContentView)?

  func setContent<Content: View>(@ViewBuilder _ content: () -> Content) {
    let configuration = UIHostingConfiguration(content: content).margins(.all, 0).minSize(width: 0, height: 0)
    if let hostedView, hostedView.supports(configuration) {
      hostedView.configuration = configuration
    } else {
      hostedView?.removeFromSuperview()
      let view = configuration.makeContentView()
      view.frame = bounds
      view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      addSubview(view)
      hostedView = view
    }
  }
}

/// One instance per feed typography generation. Measure the same SwiftUI views that the
/// cells display before sending their immutable dimensions to background row preparation.
@MainActor
final class FeedMetadataTypography {
  private weak var fontManager: FontManager?
  private let bold: Bool
  private let sizeCategory: DynamicTypeSize
  private var pronounSizes: [String: CGSize] = [:]

  init(fontManager: FontManager, bold: Bool, contentSize: UIContentSizeCategory) {
    self.fontManager = fontManager
    self.bold = bold
    sizeCategory = DynamicTypeSize(contentSize) ?? .large
  }

  func styled<V: View>(_ view: V) -> some View {
    view.environment(\.fontManager, fontManager ?? .environmentDefault)
      .environment(\.legibilityWeight, bold ? .bold : .regular)
      .dynamicTypeSize(sizeCategory)
  }

  func pronounText(_ text: String, color: Color) -> some View {
    styled(PostPronounsText(pronouns: text, color: color))
  }

  func pronounSize(_ text: String?) -> CGSize? {
    guard let text, !text.isEmpty else { return nil }
    if let size = pronounSizes[text] { return size }
    let size = idealSize(pronounText(text, color: .secondary))
    if pronounSizes.count >= 256 { pronounSizes.removeAll(keepingCapacity: true) }
    pronounSizes[text] = size
    return size
  }

  private func idealSize(_ content: some View) -> CGSize {
    var size = CGSize.zero
    ImageRenderer(content: content.fixedSize()).render { measured, _ in size = measured }
    return size
  }

  lazy var replyLineHeight = idealSize(styled(FeedReplyIndicatorLabel(title: Text(verbatim: "Ag"), color: .secondary))).height
  lazy var quoteHeaderHeight = idealSize(styled(
    PostHeaderView(displayName: "Ag", handle: "example", timeText: "1h", accessibleTime: "1h",
                   verificationKind: nil, metadataColor: .secondary)
      .textScale(.secondary)
  )).height
}
#endif
