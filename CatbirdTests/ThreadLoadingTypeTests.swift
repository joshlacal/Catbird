#if os(iOS)
  import Testing
  import UIKit

  @testable import Catbird

  @MainActor
  @Suite("Thread loading text", .serialized)
  struct ThreadLoadingTypeTests {
    @Test("Loading earlier posts can reflow while the same request is active")
    func loadingType() throws {
      let fonts = FontManager()
      let cell = LoadMoreCell(frame: CGRect(x: 0, y: 0, width: 180, height: 200))
      cell.configure(isLoading: true, fontManager: fonts)
      let stack = try #require(cell.contentView.subviews.compactMap { $0 as? UIStackView }.first)
      let label = try #require(stack.arrangedSubviews.compactMap { $0 as? UILabel }.first)
      let original = try #require(label.font)
      fonts.fontStyle = "serif"
      fonts.fontSize = "extraLarge"
      fonts.effectiveBoldText = true
      cell.configure(isLoading: true, fontManager: fonts)
      cell.layoutIfNeeded()

      let expected = AppUIFont.font(fonts, size: Typography.Size.subheadline, weight: .medium, textStyle: .subheadline)
      #expect(!label.isHidden)
      #expect(label.font == expected)
      #expect(expected.pointSize > original.pointSize)
      #expect(label.numberOfLines == 0)
      #expect(cell.contentView.bounds.contains(stack.frame))
      #expect(cell.contentView.accessibilityElementsHidden)
      cell.prepareForReuse()
      #expect(label.isHidden)
    }
  }
#endif
