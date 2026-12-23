#if os(iOS)
  import Testing
  import UIKit

  @testable import Catbird

  /// "Bold Text in Catbird" draws every weight one step heavier. SwiftUI text does this in
  /// `AppFontModifier`. UIKit text gets its fonts from `AppUIFont`, which has to do the same.
  @Suite("UIKit text follows Bold Text in Catbird", .serialized)
  @MainActor
  struct AppUIFontBoldTextTests {
    private func manager(boldText: Bool, fontStyle: String = "system") -> FontManager {
      let manager = FontManager()
      manager.fontStyle = fontStyle
      manager.effectiveBoldText = boldText
      return manager
    }

    private func weight(of font: UIFont) -> CGFloat? {
      let traits = font.fontDescriptor.object(forKey: .traits) as? [UIFontDescriptor.TraitKey: Any]
      return traits?[.weight] as? CGFloat
    }

    @Test("Every weight is drawn one step heavier")
    func everyWeightMovesUpOneStep() {
      let plain = manager(boldText: false)
      let bold = manager(boldText: true)
      let steps: [(UIFont.Weight, UIFont.Weight)] = [
        (.regular, .semibold), (.medium, .semibold), (.semibold, .bold), (.bold, .heavy)
      ]
      for (weight, heavier) in steps {
        let drawn = AppUIFont.font(bold, size: Typography.Size.body, weight: weight, textStyle: .body)
        #expect(drawn == AppUIFont.font(plain, size: Typography.Size.body, weight: heavier, textStyle: .body))
        #expect(drawn != AppUIFont.font(plain, size: Typography.Size.body, weight: weight, textStyle: .body))
      }
    }

    @Test("Views that also follow the device's Bold Text move up one step, not two")
    func deviceAwareViewsMoveUpOnce() {
      let plain = manager(boldText: false)
      let bold = manager(boldText: true)

      let row = FeedRowTypography.resolved(
        fontManager: bold, boldText: true, contentSize: UIApplication.shared.preferredContentSizeCategory)
      #expect(row.body == AppUIFont.font(plain, size: Typography.Size.body, weight: .semibold, textStyle: .body))
      #expect(row.name == AppUIFont.font(plain, size: Typography.Size.headline, weight: .bold, textStyle: .headline))

      let actions = FeedActionBarFonts.resolved(fontManager: bold, boldText: true)
      #expect(
        actions.icon == AppUIFont.font(plain, size: Typography.Size.callout, weight: .bold, textStyle: .callout))

      let trending = TrendingInterstitialTypography.resolved(fontManager: bold, traits: .current)
      #expect(
        trending.caption
          == AppUIFont.font(plain, size: Typography.Size.caption, weight: .semibold, textStyle: .caption1))

      let footer = FeedPaginationFooterCell()
      footer.configure(state: .end, fontManager: bold, onRetry: {})
      #expect(
        footer.endLabelForTesting?.attributedText?.attribute(.font, at: 0, effectiveRange: nil) as? UIFont
          == AppUIFont.font(plain, size: Typography.Size.footnote, weight: .semibold, textStyle: .footnote))
    }

    @Test("The profile's tabs move up one step, not two")
    func segmentedControlMovesUpOnce() {
      guard #available(iOS 26.0, *) else { return }
      let plain = manager(boldText: false)
      let control = CatbirdSegmentedControlView()
      control.configure(
        titles: ["Posts", "Replies"], selectedIndex: 0, accessibilityIdentifier: "tabs", accessibilityLabel: "Tabs",
        fontManager: manager(boldText: true))

      // The control resolves its fonts in bold traits, so what it should match has to be as well.
      UITraitCollection.current.modifyingTraits { $0.legibilityWeight = .bold }.performAsCurrent {
        for (state, weight) in [(UIControl.State.normal, UIFont.Weight.semibold), (.selected, .bold)] {
          #expect(
            control.segmentedControl.titleTextAttributes(for: state)?[.font] as? UIFont
              == AppUIFont.font(plain, size: Typography.Size.subheadline, weight: weight, textStyle: .subheadline))
        }
      }
    }

    /// A post's metadata font is measured from the row's, which already includes Bold Text. In these
    /// two styles, at these sizes, the measured weight goes back through `AppUIFont`.
    @Test("Post metadata moves up one step, not two", arguments: ["rounded", "monospaced"])
    func measuredWeightMovesUpOnce(fontStyle: String) throws {
      let plain = manager(boldText: false, fontStyle: fontStyle)
      let bold = manager(boldText: true, fontStyle: fontStyle)
      // A point apart, so the second isn't answered from what the first left in the cache.
      let expected = SecondaryTextScaleFont.resolve(
        from: AppUIFont.font(plain, size: 15.5, weight: .semibold, textStyle: .body), fontManager: plain,
        baseRoleSize: 15.5)
      let drawn = SecondaryTextScaleFont.resolve(
        from: AppUIFont.font(bold, size: 16.5, weight: .regular, textStyle: .body), fontManager: bold,
        baseRoleSize: 16.5)
      #expect(try #require(weight(of: drawn.font)) == weight(of: expected.font))
    }
  }
#endif
