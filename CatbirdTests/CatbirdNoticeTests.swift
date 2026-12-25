#if os(iOS)
  import SwiftUI
  import Testing
  import UIKit

  @testable import Catbird

  /// What a notice offers, when its action is written as a trailing closure, as most of the app does.
  @Suite("Notices", .serialized, .timeLimit(.minutes(1)))
  @MainActor
  struct CatbirdNoticeTests {
    @Test("An action has a button with its own title")
    func actionTitle() async throws {
      let notice = CatbirdNotice(message: Text(verbatim: "Couldn’t load"), actionTitle: Text(verbatim: "Retry")) {}
      let labels = try await self.buttons(of: notice).map(\.label)
      #expect(labels == ["Retry"])
    }

    @Test("An action with a title to translate has a button with that title")
    func translatedActionTitle() async throws {
      let notice = CatbirdNotice(message: "Couldn’t load", actionTitle: "Retry") {}
      let labels = try await self.buttons(of: notice).map(\.label)
      #expect(labels == ["Retry"])
    }

    @Test("A notice that can only be dismissed has nothing but the ✕")
    func dismiss() async throws {
      let notice = CatbirdNotice(message: Text(verbatim: "Couldn’t load"), onDismiss: {})
      let identifiers = try await self.buttons(of: notice).map(\.identifier)
      #expect(identifiers == ["catbird.notice.dismiss"])
    }

    @Test("As a row of a list it has no outline, which the rounder corners of the list would cut")
    func row() throws {
      let outline = try self.colors(of: CatbirdNotice(message: Text(verbatim: "Offline")))
      #expect(outline.edge != outline.inside)
      let row = try self.colors(of: CatbirdNotice(message: Text(verbatim: "Offline")).catbirdNoticeRow())
      #expect(row.edge == row.inside)
    }

    /// The color at the left edge, where an outline would be, and right behind it.
    private func colors(of notice: some View) throws -> (edge: [Int], inside: [Int]) {
      let renderer = ImageRenderer(content: notice.frame(width: 300))
      renderer.scale = 2
      let pixels = try RenderedPixels(image: try #require(renderer.cgImage), scale: 2)
      let colors = [0, 8].map { column in
        let color = pixels.color(column: column, row: pixels.height / 2)
        return [color.red, color.green, color.blue]
      }
      return (colors[0], colors[1])
    }

    private func buttons(of notice: CatbirdNotice) async throws -> [AppAccessibility.Element] {
      let restoreAccessibility = AppAccessibility.enable()
      defer { restoreAccessibility() }
      let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      let window = UIWindow(windowScene: scene)
      let host = UIHostingController(rootView: notice)
      window.rootViewController = host
      window.isHidden = false
      defer {
        window.isHidden = true
        window.rootViewController = nil
      }
      try await PostListTestSupport.waitUntil(window: window) { !AppAccessibility.elements(in: host.view).isEmpty }
      return AppAccessibility.elements(in: host.view).filter { $0.traits.contains(.button) }
    }
  }
#endif
