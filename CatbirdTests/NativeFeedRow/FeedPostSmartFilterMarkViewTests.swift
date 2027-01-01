#if os(iOS)
  import Testing
  import UIKit
  @testable import Catbird

  @Suite("Smart Filter mark on UIKit feed rows")
  @MainActor
  struct FeedPostSmartFilterMarkViewTests {
    private let font = UIFont.preferredFont(forTextStyle: .caption2)

    @Test("The mark joins the row's reading order while it shows and leaves it when the post settles")
    func readingOrder() {
      let row = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 120))
      let text = UIView()
      row.accessibilityElements = [text]
      let mark = FeedPostSmartFilterMarkView()
      row.addSubview(mark)

      mark.show(postID: "one", font: font)
      #expect(!mark.isHidden)
      #expect(mark.accessibilityLabel == "Smart Filter classification pending")
      #expect(row.accessibilityElements?.count == 2)
      mark.show(postID: "one", font: font)
      #expect(row.accessibilityElements?.count == 2)

      mark.stop()
      #expect(mark.isHidden)
      #expect(row.accessibilityElements?.count == 1)
    }

    @Test("A mark that hid by itself stays hidden for its post and shows again for the next one")
    func hidesByItself() async throws {
      let mark = FeedPostSmartFilterMarkView(visibleDuration: .milliseconds(20))
      mark.show(postID: "one", font: font)
      let deadline = ContinuousClock.now + .seconds(5)
      while !mark.isHidden, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
      #expect(mark.isHidden)
      mark.show(postID: "one", font: font)
      #expect(mark.isHidden)
      mark.show(postID: "two", font: font)
      #expect(!mark.isHidden)
    }

    @Test("The mark sits in the top trailing corner for both reading directions")
    func corner() {
      let mark = FeedPostSmartFilterMarkView()
      mark.show(postID: "one", font: font)
      mark.semanticContentAttribute = .forceLeftToRight
      mark.place(inWidth: 390)
      #expect(mark.frame.minY == Space.sm)
      #expect(abs(mark.frame.maxX - (390 - Space.sm)) < 0.01)
      mark.semanticContentAttribute = .forceRightToLeft
      mark.place(inWidth: 390)
      #expect(mark.frame.minX == Space.sm)
    }
  }
#endif
