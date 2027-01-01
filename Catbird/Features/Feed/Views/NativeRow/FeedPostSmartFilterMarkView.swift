#if os(iOS)
  import UIKit

  // MARK: - Feed Post Smart Filter Mark

  /// The sparkles in the top trailing corner of a post that the reader's Smart Filters are still
  /// looking at. The mark hides after a few seconds, as on the Mac row, even when no answer came.
  final class FeedPostSmartFilterMarkView: UIImageView {
    private var postID: String?
    private var hideTask: Task<Void, Never>?
    private let visibleDuration: Duration

    init(visibleDuration: Duration = .seconds(3)) {
      self.visibleDuration = visibleDuration
      super.init(frame: .zero)
      tintColor = .tertiaryLabel
      isUserInteractionEnabled = false
      isHidden = true
      isAccessibilityElement = true
      accessibilityTraits = .image
      accessibilityLabel = String(localized: "Smart Filter classification pending")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Shows the mark for a post. Configuring the same post again neither restarts the wait nor
    /// brings back a mark that already hid.
    func show(postID: String, font: UIFont) {
      preferredSymbolConfiguration = UIImage.SymbolConfiguration(font: font)
      if image == nil { image = UIImage(systemName: "sparkles") }
      guard self.postID != postID else {
        if !isHidden { addToReadingOrder() }
        return
      }
      hideTask?.cancel()
      self.postID = postID
      isHidden = false
      addToReadingOrder()
      let visibleDuration = visibleDuration
      hideTask = Task { [weak self] in
        do { try await Task.sleep(for: visibleDuration) } catch { return }
        self?.hide()
      }
    }

    /// Hides the mark because the post was classified or its cell moved on to another post.
    func stop() {
      hideTask?.cancel()
      hideTask = nil
      postID = nil
      if !isHidden { hide() }
    }

    /// Puts the mark in the top trailing corner of a row of the given width.
    func place(inWidth width: CGFloat) {
      let size = intrinsicContentSize
      let isRightToLeft = effectiveUserInterfaceLayoutDirection == .rightToLeft
      let leading = isRightToLeft ? Space.sm : width - Space.sm - size.width
      let target = CGRect(origin: CGPoint(x: leading, y: Space.sm), size: size)
      if frame != target { frame = target }
    }

    private func hide() {
      isHidden = true
      superview?.accessibilityElements?.removeAll { ($0 as? UIView) === self }
    }

    /// The cell lists its reading order itself, so the mark has to be part of that list to be read.
    private func addToReadingOrder() {
      guard let superview, let elements = superview.accessibilityElements,
        !elements.contains(where: { ($0 as? UIView) === self })
      else { return }
      superview.accessibilityElements = elements + [self]
    }
  }
#endif
