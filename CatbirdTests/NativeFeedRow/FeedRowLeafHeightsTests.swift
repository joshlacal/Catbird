#if os(iOS)
  import SwiftUI
  import Testing
  import UIKit
  @testable import Catbird

  /// The heights feed rows reserve for their SwiftUI views.
  @MainActor
  @Suite("Feed row SwiftUI view heights")
  struct FeedRowLeafHeightsTests {
    private let heights = FeedRowLeafHeights()

    private func key(width: CGFloat = 300, generation: Int = 0) throws -> FeedRowLeafHeights.Key {
      FeedRowLeafHeights.Key(
        id: FeedRowLeafID(postID: "one", section: .main, slot: .embed), width: width,
        signature: FeedPostContentSignature(try FeedRowTestPosts.cachedPost()), revealGeneration: generation,
        viewportWidth: 402, viewportHeight: 874)
    }

    private func height(_ value: CGFloat, for key: FeedRowLeafHeights.Key) -> CGFloat {
      heights.height(of: AnyView(Color.clear.frame(height: value)), key: key, traits: nil)
    }

    @Test("What the reader opens in a view holds while the view is on screen, and no longer")
    func openedView() throws {
      let key = try key()
      #expect(height(40, for: key) == 40)
      #expect(heights.record(200, for: key, scale: 3) == 200)
      #expect(height(40, for: key) == 200)
      heights.release(key)
      #expect(height(40, for: key) == 40, "the row scrolls back with the view closed")
    }

    @Test("A choice made in another row does not close an opened view")
    func otherReveal() throws {
      let before = try key()
      _ = height(40, for: before)
      _ = heights.record(200, for: before, scale: 3)
      #expect(height(40, for: try key(generation: 1)) == 200)
    }

    @Test("A choice that changes the view's own first height, or a new width, measures it again")
    func ownReveal() throws {
      let before = try key()
      _ = height(40, for: before)
      _ = heights.record(200, for: before, scale: 3)
      #expect(height(150, for: try key(generation: 1)) == 150)
      #expect(height(60, for: try key(width: 500)) == 60)
    }

    @Test("A view that closes again gets its first height back")
    func closedAgain() throws {
      let key = try key()
      _ = height(40, for: key)
      _ = heights.record(200, for: key, scale: 3)
      _ = heights.record(40, for: key, scale: 3)
      #expect(height(40, for: key) == 40)
    }

    @Test("A new text size measures every view again")
    func invalidated() throws {
      let key = try key()
      #expect(height(40, for: key) == 40)
      #expect(height(55, for: key) == 40)
      heights.removeAll()
      #expect(height(55, for: key) == 55)
    }

    @Test("A view reports that its row let go of it once, on another view or none")
    func release() {
      let view = FeedRowLeafView(frame: CGRect(x: 0, y: 0, width: 300, height: 40))
      var released: [String] = []
      func content(_ postID: String) -> FeedRowLeafContent {
        FeedRowLeafContent(
          id: FeedRowLeafID(postID: postID, section: .main, slot: .embed), view: AnyView(Color.clear),
          onHeightChange: { _ in }, onRelease: { released.append(postID) })
      }
      view.show(content("one"))
      view.show(content("one"))
      #expect(released.isEmpty)
      view.show(content("two"))
      #expect(released == ["one"])
      view.clear()
      view.clear()
      #expect(released == ["one", "two"])
    }
  }
#endif
