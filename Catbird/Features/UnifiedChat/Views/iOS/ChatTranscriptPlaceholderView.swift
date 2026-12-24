#if os(iOS)
  import SwiftUI
  import UIKit

  /// Holds what a chat shows until it has messages, such as a greeting or a failure, centered in
  /// the space between the header and the input.
  ///
  /// The transcript stays transparent until it has messages, so it takes no touches before then.
  /// This view scrolls in its place: a swipe down puts the keyboard away, and text taller than the
  /// space can be read to the end.
  final class ChatTranscriptPlaceholderView: UIScrollView {
    private let content: UIView
    /// Yields to content taller than the space, which then scrolls.
    private lazy var spaceHeight = self.contentLayoutGuide.heightAnchor.constraint(
      equalTo: self.frameLayoutGuide.heightAnchor
    )

    init(content: UIView) {
      self.content = content
      super.init(frame: .zero)
      self.contentInsetAdjustmentBehavior = .never
      self.automaticallyAdjustsScrollIndicatorInsets = false
      self.keyboardDismissMode = .interactive
      self.alwaysBounceVertical = true
      self.scrollsToTop = false

      content.translatesAutoresizingMaskIntoConstraints = false
      self.addSubview(content)
      self.spaceHeight.priority = .defaultHigh - 1
      NSLayoutConstraint.activate([
        self.spaceHeight,
        self.contentLayoutGuide.widthAnchor.constraint(equalTo: self.frameLayoutGuide.widthAnchor),
        content.leadingAnchor.constraint(equalTo: self.contentLayoutGuide.leadingAnchor),
        content.trailingAnchor.constraint(equalTo: self.contentLayoutGuide.trailingAnchor),
        content.centerYAnchor.constraint(equalTo: self.contentLayoutGuide.centerYAnchor),
        content.topAnchor.constraint(greaterThanOrEqualTo: self.contentLayoutGuide.topAnchor)
      ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }

    /// The parts the header and the input cover.
    override var contentInset: UIEdgeInsets {
      didSet {
        guard self.contentInset != oldValue else { return }
        self.verticalScrollIndicatorInsets = self.contentInset
        self.spaceHeight.constant = -(self.contentInset.top + self.contentInset.bottom)
      }
    }

    /// Holds the text still when a swipe has nothing to scroll. It would otherwise follow the
    /// finger behind the input, then jump back once the keyboard starts to move.
    override func layoutSubviews() {
      super.layoutSubviews()
      let space = self.bounds.height - self.contentInset.top - self.contentInset.bottom
      let scrolled = self.contentOffset.y + self.contentInset.top
      self.content.transform = CGAffineTransform(
        translationX: 0,
        y: self.content.bounds.height > space ? min(scrolled, 0) : scrolled
      )
    }

    /// With nothing to show, touches go to the messages underneath.
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
      self.content.bounds.height > 0 && super.point(inside: point, with: event)
    }
  }

  extension ChatCollectionViewController {
    /// Shows `host` where the messages go, until there are some.
    func embedPlaceholder<Content: View>(_ host: UIHostingController<Content>) {
      let placeholder = ChatTranscriptPlaceholderView(content: host.view)
      // After the view has loaded, which can set these itself.
      host.safeAreaRegions = []
      host.sizingOptions = .intrinsicContentSize

      placeholder.frame = self.view.bounds
      placeholder.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      placeholder.contentInset = self.collectionView.contentInset
      self.addChild(host)
      self.view.insertSubview(placeholder, aboveSubview: self.collectionView)
      host.didMove(toParent: self)
      self.placeholderView = placeholder
    }
  }
#endif
