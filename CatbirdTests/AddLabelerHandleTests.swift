#if os(iOS)
  import Petrel
  import SwiftUI
  import Testing
  import UIKit

  @testable import Catbird

  @MainActor
  struct AddLabelerHandleTests {
    @Test("The moderation service example stays readable beside a short field prompt")
    func handleExample() async throws {
      let client = await ATProtoClient(baseURL: try #require(URL(string: "https://service-form.invalid")))
      let state = AppState(userDID: "did:plc:serviceformfixture", client: client)
      defer { state.cleanup() }
      let fonts = state.fontManager
      fonts.fontStyle = "serif"
      fonts.fontSize = "extraLarge"
      let content = AddLabelerView()
        .environment(state)
        .environment(\.fontManager, fonts)
        .dynamicTypeSize(.accessibility3)
      let restore = AppAccessibility.enable()
      defer { restore() }
      let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      let window = UIWindow(windowScene: scene)
      let parent = UIViewController()
      window.rootViewController = parent
      let host = UIHostingController(rootView: content)
      parent.addChild(host)
      parent.view.addSubview(host.view)
      host.view.frame = CGRect(x: 0, y: 0, width: 320, height: 640)
      host.didMove(toParent: parent)
      window.isHidden = false
      defer { window.isHidden = true }

      let example = String(localized: "Handle (e.g. moderation.example.com)")
      let deadline = ContinuousClock.now.advanced(by: .seconds(4))
      var items: [AppAccessibility.Element]
      repeat {
        host.view.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(25))
        items = AppAccessibility.elements(in: host.view)
      } while !items.contains(where: { $0.label == example }) && ContinuousClock.now < deadline

      let preview = UIGraphicsImageRenderer(bounds: host.view.bounds).image { _ in
        host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
      }
      Attachment.record(try #require(preview.pngData()), named: "add-service-narrow-serif.png")
      let hint = try #require(items.first { $0.label == example && $0.traits.contains(.header) })
      #expect(host.view.bounds.width == 320)
      #expect(hint.frame.minX >= 0 && hint.frame.maxX <= host.view.bounds.maxX)
      let line = AppUIFont.font(fonts, size: AppTextRole.body.baseSize, weight: .semibold, textStyle: .body)
      #expect(hint.frame.height > line.lineHeight * 1.5)
      #expect(items.contains { $0.label == String(localized: "Handle") })
    }
  }
#endif
