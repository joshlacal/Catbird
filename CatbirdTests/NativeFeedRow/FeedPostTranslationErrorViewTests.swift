#if os(iOS)
  import Testing
  import UIKit
  @testable import Catbird

  // MARK: - Failed Translation Tests

  @Suite("Feed post failed translation")
  @MainActor
  struct FeedPostTranslationErrorViewTests {
    private static let text = "Bonjour tout le monde, je suis très content de vous retrouver ce matin."
    private static let message = "Translation isn't available right now. Try again later."

    private struct Shown {
      let view: FeedPostLanguageLineView
      let layout: FeedRowLayoutEngine.LanguageLineLayout
      let typography: FeedRowTypography
      let plain: NativeFeedRowLanguageLineContent
    }

    /// The line of a French post whose translation failed.
    private static func failedLine(
      contentSize: UIContentSizeCategory = .large, width: CGFloat = 300
    ) -> Shown {
      let typography = NativeFeedRowTestFactory.typography(contentSize: contentSize)
      let colors = NativeFeedRowCoordinator.RowColors(
        themeManager: ThemeManager(fontManager: FontManager()), increaseContrast: false)
      let plain = NativeFeedRowLanguageLineContent(
        text: "Translate from French", offersTranslation: true, typography: typography, color: .label,
        sourceLanguageCode: "fr")
      let content = plain.showing(
        .failed(message), original: text, from: "fr", typography: typography, colors: colors)
      let layout = FeedRowLayoutEngine.languageLineLayout(
        content.layoutInput, width: width, typography: typography, scale: 3)
      let view = FeedPostLanguageLineView(frame: CGRect(x: 0, y: 0, width: width, height: layout.height))
      view.configure(content, typography: typography)
      view.layoutIfNeeded()
      return Shown(view: view, layout: layout, typography: typography, plain: plain)
    }

    @Test("The box spans the row and holds the reason and two full-size buttons")
    func boxHoldsReasonAndButtons() throws {
      let shown = Self.failedLine()
      let error = try #require(shown.view.errorViewForTesting)
      error.layoutIfNeeded()
      #expect(error.frame.width == 300)
      #expect(error.frame.maxY <= shown.view.bounds.maxY)
      #expect(error.iconViewForTesting.image != nil)
      #expect(error.messageLabel.text == Self.message)
      #expect(error.iconViewForTesting.frame.maxX < error.messageLabel.frame.minX)
      for button in [error.retryButton, error.languageButton] {
        #expect(button.frame.height >= ControlHeight.minHitTarget)
        #expect(button.frame.width >= ControlHeight.minHitTarget)
        #expect(error.bounds.contains(button.frame))
        button.layoutIfNeeded()
        #expect(button.capsuleFrameForTesting.height >= ControlHeight.sm)
        #expect(button.bounds.contains(button.capsuleFrameForTesting))
      }
      #expect(error.retryButton.frame.minY == error.languageButton.frame.minY)
      #expect(error.retryButton.frame.maxX < error.languageButton.frame.minX)
    }

    @Test(
      "The reason and the buttons fit at every text size, one below the other when they have to be",
      arguments: [UIContentSizeCategory.extraSmall, .extraExtraExtraLarge, .accessibilityExtraExtraExtraLarge])
    func fitsAtEveryTextSize(contentSize: UIContentSizeCategory) throws {
      let shown = Self.failedLine(contentSize: contentSize, width: 220)
      let error = try #require(shown.view.errorViewForTesting)
      let label = error.messageLabel
      let needed = label.sizeThatFits(CGSize(width: label.frame.width, height: .greatestFiniteMagnitude))
      #expect(label.frame.height >= needed.height - 1)
      #expect(!label.frame.intersects(error.languageButton.frame.insetBy(dx: 0, dy: 1)))
      #expect(!error.retryButton.frame.intersects(error.languageButton.frame))
      #expect(error.bounds.contains(error.retryButton.frame) && error.bounds.contains(error.languageButton.frame))
      if contentSize == .accessibilityExtraExtraExtraLarge {
        #expect(error.languageButton.frame.minY >= error.retryButton.frame.maxY)
      }
    }

    @Test("The buttons take touches; the rest of the box leaves them to the post")
    func onlyButtonsTakeTouches() throws {
      let shown = Self.failedLine()
      let error = try #require(shown.view.errorViewForTesting)
      for button in [error.retryButton, error.languageButton] {
        let point = button.convert(CGPoint(x: button.bounds.midX, y: button.bounds.midY), to: shown.view)
        #expect(shown.view.hitTest(point, with: nil) === button)
      }
      let words = error.convert(error.messageLabel.center, to: shown.view)
      #expect(shown.view.hitTest(words, with: nil) == nil)
    }

    @Test("Retry translates again, and Language opens a menu on a tap")
    func buttonsAct() throws {
      let shown = Self.failedLine()
      let error = try #require(shown.view.errorViewForTesting)
      var retries = 0
      shown.view.onTranslate = { retries += 1 }
      shown.view.languageMenu = { [UIAction(title: "Spanish") { _ in }] }
      error.retryButton.sendActions(for: .touchUpInside)
      #expect(retries == 1)
      #expect(error.languageButton.showsMenuAsPrimaryAction)
      #expect(error.languageButton.menu?.children.count == 1)
      #expect(error.languageMenu?().map(\.title) == ["Spanish"])

      shown.view.prepareForReuse()
      error.retryButton.sendActions(for: .touchUpInside)
      #expect(retries == 1)
      #expect(error.languageMenu?().isEmpty == true)
    }

    @Test("VoiceOver reaches the line, the reason and both buttons, then one line again")
    func accessibilityElements() throws {
      let shown = Self.failedLine()
      let error = try #require(shown.view.errorViewForTesting)
      var retries = 0
      shown.view.onTranslate = { retries += 1 }
      #expect(!shown.view.isAccessibilityElement)
      let elements = try #require(shown.view.accessibilityElements)
      #expect(elements.count == 4)
      let line = try #require(elements.first as? UIAccessibilityElement)
      #expect(line.accessibilityLabel == "Translate from French")
      #expect(line.accessibilityTraits.contains(.button))
      #expect(!line.accessibilityFrameInContainerSpace.isEmpty)
      #expect(line.accessibilityActivate())
      #expect(retries == 1)
      #expect(elements[1] as? UILabel === error.messageLabel)
      #expect(elements[2] as? UIButton === error.retryButton)
      #expect(elements[3] as? UIButton === error.languageButton)

      shown.view.configure(shown.plain, typography: shown.typography)
      #expect(shown.view.isAccessibilityElement)
      #expect(shown.view.accessibilityElements == nil)
      #expect(error.isHidden)
    }
  }
#endif
