#if os(iOS) && DEBUG
  import SwiftUI
  import Testing
  import UIKit

  @testable import Catbird

  @MainActor
  @Suite("Choose Topics actions")
  struct TopicSelectionActionsTests {
    @Test("The prompt and hint grow above Continue in a narrow column", arguments: [false, true])
    func instructionsWrap(selected: Bool) {
      // Catbird scales text from its own snapshot, independently of SwiftUI's size.
      let previousCategory = FontManager.overrideContentSizeCategory
      FontManager.overrideContentSizeCategory = .accessibilityExtraExtraExtraLarge
      defer { FontManager.overrideContentSizeCategory = previousCategory }
      let fonts = FontManager()
      fonts.maxDynamicTypeSize = "accessibility5"
      fonts.refreshContentSizeCategory()
      let actions = TopicSelectionActions(
        headline: selected ? "1 topic feed · 3 groups" : "Select a topic or group",
        hint: selected ? "Next: feeds & optional accounts" : "Tap Peek to read sample posts",
        canContinue: selected
      ) {}
      .environment(\.fontManager, fonts)
      .dynamicTypeSize(.accessibility5)
      let host = UIHostingController(rootView: actions)
      func fitting(_ width: CGFloat) -> CGSize {
        host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
      }
      let wide = fitting(1200)
      let phone = fitting(332)
      let narrow = fitting(224)
      #expect(wide.height >= ControlHeight.minHitTarget)
      #expect(phone.width <= 333)
      #expect(narrow.width <= 225)
      #expect(
        phone.height >= wide.height + ControlHeight.minHitTarget,
        "Phone \(phone), wide \(wide)")
      #expect(narrow.height > phone.height)
    }
  }
#endif
