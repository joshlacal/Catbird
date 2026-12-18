#if os(iOS)
  import Testing
  import UIKit
  @testable import Catbird

  /// `NSAdaptiveImageGlyph` (inline Bluemoji) only renders under TextKit 2.
  /// Touching `UITextView.layoutManager` (or `textContainer.layoutManager`)
  /// silently downgrades the view to TextKit 1 compatibility mode, after which
  /// `textLayoutManager` becomes nil and adaptive image glyphs draw as nothing.
  @Suite("SelectableTextView TextKit 2")
  @MainActor
  struct SelectableTextViewTextKitTests {

    @Test("measurement path keeps TextKit 2 active")
    func measurementKeepsTextKit2() {
      let view = SelectableSelfSizingTextView()
      view.supportsAdaptiveImageGlyph = true
      view.attributedText = NSAttributedString(string: "test test :test1: yay")
      view.frame = CGRect(x: 0, y: 0, width: 320, height: 100)

      // Exercise every sizing entry point the SwiftUI wrapper uses.
      _ = view.sizeThatFits(CGSize(width: 320, height: CGFloat.greatestFiniteMagnitude))
      _ = view.intrinsicContentSize
      view.layoutIfNeeded()

      #expect(
        view.textLayoutManager != nil,
        "sizing forced a TextKit 1 fallback — adaptive image glyphs will not render")
    }

    /// SwiftUI probes the thread anchor's text with an unbounded width, then hands
    /// back the same frame it already had. The probe must not leave the live text
    /// container at that width, or the body draws as one line past the view's edge.
    @Test("an unbounded width probe leaves the text wrapped at the view's width")
    func unboundedProbeKeepsWrapping() throws {
      let view = SelectableSelfSizingTextView()
      view.isScrollEnabled = false
      view.textContainer.lineFragmentPadding = 0
      view.textContainerInset = .zero
      view.textContainer.widthTracksTextView = true
      view.attributedText = NSAttributedString(
        string: "what about this? eh i still feel like the subtitle wraps a bit too eagerly here",
        attributes: [
          .font: AppUIFont.font(FontManager(), size: 23, weight: .regular, textStyle: .title2)
        ]
      )
      let frame = CGRect(x: 0, y: 0, width: 240, height: 200)
      view.frame = frame
      view.layoutIfNeeded()
      let wrappedHeight = try #require(view.textLayoutManager).usageBoundsForTextContainer.height

      _ = view.sizeThatFits(
        CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
      view.frame = frame
      view.layoutIfNeeded()

      #expect(
        abs(view.textContainer.size.width - frame.width) < 0.5,
        "text container width \(view.textContainer.size.width), view width \(frame.width)")
      let manager = try #require(view.textLayoutManager)
      manager.ensureLayout(for: manager.documentRange)
      #expect(
        abs(manager.usageBoundsForTextContainer.height - wrappedHeight) < 0.5,
        "laid-out height \(manager.usageBoundsForTextContainer.height), wrapped \(wrappedHeight)")
      #expect(manager.usageBoundsForTextContainer.width <= frame.width + 0.5)
    }
  }
#endif
