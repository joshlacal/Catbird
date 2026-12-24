#if os(iOS) && DEBUG
  import SwiftUI
  import Testing
  import UIKit

  @testable import Catbird

  @MainActor
  @Suite("Quoted post author in the composer")
  struct ComposerQuoteAuthorTests {
    @Test(
      "The handle moves below the name when they no longer fit together",
      arguments: [LayoutDirection.leftToRight, .rightToLeft])
    func narrowHeader(direction: LayoutDirection) {
      // Catbird scales text from its own snapshot, independently of SwiftUI's size.
      let previousCategory = FontManager.overrideContentSizeCategory
      FontManager.overrideContentSizeCategory = .accessibilityExtraExtraExtraLarge
      defer { FontManager.overrideContentSizeCategory = previousCategory }
      let fonts = FontManager()
      fonts.maxDynamicTypeSize = "accessibility5"
      fonts.refreshContentSizeCategory()
      let author = ComposerQuoteAuthor(name: "Local Search Author", handle: "search-author.test", verification: nil)
        .environment(\.layoutDirection, direction)
        .environment(\.fontManager, fonts)
        .dynamicTypeSize(.accessibility5)
      let host = UIHostingController(rootView: author)
      func size(width: CGFloat) -> CGSize {
        host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
      }
      let wide = size(width: 1600)
      let narrow = size(width: 245)
      #expect(wide.width > 245)
      #expect(narrow.width <= 246)
      #expect(narrow.height > wide.height * 1.5)
      let compact = size(width: 130)
      #expect(compact.height > narrow.height, "Compact \(compact), narrow \(narrow)")
    }
  }
#endif
