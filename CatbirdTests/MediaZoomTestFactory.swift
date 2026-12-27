#if os(iOS)
  import Foundation
  import Testing
  import UIKit
  @testable import Catbird

  @MainActor
  enum MediaZoomTestFactory {
    struct StubLoadError: Error {}

    static func makeImage(size: CGSize) -> UIImage {
      let format = UIGraphicsImageRendererFormat()
      format.scale = 1
      let renderer = UIGraphicsImageRenderer(size: size, format: format)
      return renderer.image { ctx in
        UIColor.systemTeal.setFill()
        ctx.fill(CGRect(origin: .zero, size: size))
      }
    }

    static func makeWindowHost() throws -> (UIWindow, UIViewController) {
      let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      let window = UIWindow(windowScene: scene)
      let controller = UIViewController()
      controller.view.frame = CGRect(x: 0, y: 0, width: 393, height: 852)
      window.rootViewController = controller
      window.isHidden = false
      window.layoutIfNeeded()
      return (window, controller)
    }

    static func makeMultiItems() throws -> [MediaViewerItem] {
      [
        MediaViewerItem(
          id: "post-multi#0",
          fullURL: try #require(URL(string: "https://cdn.bsky.app/img/m0.jpg")),
          aspectRatio: CGSize(width: 1200, height: 900),
          altText: "First photo description"
        ),
        MediaViewerItem(
          id: "post-multi#1",
          fullURL: try #require(URL(string: "https://cdn.bsky.app/img/m1.jpg")),
          aspectRatio: CGSize(width: 1200, height: 900),
          altText: nil
        ),
        MediaViewerItem(
          id: "post-multi#2",
          fullURL: try #require(URL(string: "https://cdn.bsky.app/img/m2.jpg")),
          aspectRatio: CGSize(width: 1200, height: 900),
          altText: "Third photo description"
        )
      ]
    }

    static func waitUntil(
      timeout: Duration = .seconds(1),
      condition: @MainActor () -> Bool
    ) async {
      let deadline = ContinuousClock.now + timeout
      while !condition() && ContinuousClock.now < deadline {
        await Task.yield()
        try? await Task.sleep(for: .milliseconds(5))
      }
    }
  }
#endif
