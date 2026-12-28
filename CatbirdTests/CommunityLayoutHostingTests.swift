#if DEBUG && os(iOS)
  import Petrel
  import SwiftUI
  import UIKit
  import XCTest

  @testable import Catbird

  /// These are fixed SwiftUI viewports in the current test host. iPad window and sheet
  /// presentation need a separate device check.
  @MainActor
  final class CommunityLayoutHostingTests: XCTestCase {
    private enum Screen: String {
      case directory, community

      var controls: [String] {
        switch self {
        case .directory: ["communities.row.4155", "communities.row.6068"]
        case .community: ["community.save", "community.choose"]
        }
      }
    }

    func testCompactDirectory() async throws {
      try await capture(.directory, widthClass: .compact)
    }

    func testRegularDirectory() async throws {
      try await capture(.directory, widthClass: .regular)
    }

    func testCompactDetail() async throws {
      try await capture(.community, widthClass: .compact)
    }

    func testRegularDetail() async throws {
      try await capture(.community, widthClass: .regular)
    }

    private func capture(_ screen: Screen, widthClass: UIUserInterfaceSizeClass) async throws {
      let size = widthClass == .compact ? CGSize(width: 320, height: 700) : CGSize(width: 744, height: 1133)
      let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
      let server = ProfileSectionStubProtocol.makeServer()
      defer { ProfileSectionStubProtocol.release(server) }
      let client = try await ModerationStateNetworkHook.withProtocol(ProfileSectionStubProtocol.self) {
        await ATProtoClient(baseURL: server.baseURL)
      }
      let restore = AppAccessibility.enable()
      defer { restore() }
      let previous = scene.windows.first(where: \.isKeyWindow)
      let window = UIWindow(windowScene: scene)
      let parent = UIViewController()
      let fixture = OnboardingIntelligenceUIFixture(offlineScreen: screen.rawValue, client: client)
        .environment(\.scenePhase, .active)
        .environment(\.dynamicTypeSize, .large)
      let host = UIHostingController(rootView: fixture)
      host.traitOverrides.horizontalSizeClass = widthClass
      host.traitOverrides.preferredContentSizeCategory = .large
      window.rootViewController = parent
      mount(host, in: parent, size: size)
      window.makeKeyAndVisible()
      defer {
        window.isHidden = true
        window.rootViewController = nil
        window.windowScene = nil
        previous?.makeKey()
      }

      let frames = try await waitForControls(screen.controls, in: host.view)
      XCTAssertEqual(host.view.traitCollection.horizontalSizeClass, widthClass)
      XCTAssertEqual(host.view.bounds.size, size)
      for frame in frames {
        XCTAssertGreaterThanOrEqual(frame.minX, -1)
        XCTAssertLessThanOrEqual(frame.maxX, size.width + 1)
        XCTAssertGreaterThanOrEqual(min(frame.width, frame.height), ControlHeight.minHitTarget)
        XCTAssertTrue(frame.intersects(host.view.bounds))
      }
      if frames.count == 2 {
        XCTAssertFalse(frames[0].intersects(frames[1]))
      }
      try attach(host.view, name: "\(screen.rawValue)-\(Int(size.width))x\(Int(size.height))", frames: frames)
    }

    // A phone's UIWindow can retain its device size. Constrain and measure the receiving child.
    private func mount(_ child: UIViewController, in parent: UIViewController, size: CGSize) {
      parent.addChild(child)
      parent.view.addSubview(child.view)
      child.view.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        child.view.topAnchor.constraint(equalTo: parent.view.topAnchor),
        child.view.leftAnchor.constraint(equalTo: parent.view.leftAnchor),
        child.view.widthAnchor.constraint(equalToConstant: size.width),
        child.view.heightAnchor.constraint(equalToConstant: size.height)
      ])
      child.didMove(toParent: parent)
    }

    private func waitForControls(_ identifiers: [String], in view: UIView) async throws -> [CGRect] {
      let deadline = ContinuousClock.now + .seconds(10)
      var previous: [CGRect] = []
      var lastSummary = "[]"
      repeat {
        view.window?.layoutIfNeeded()
        view.layoutIfNeeded()
        let elements = AppAccessibility.elements(in: view)
        lastSummary = elements.prefix(20).map {
          "\($0.identifier ?? "-")|\($0.label ?? "-")|btn=\($0.traits.contains(.button))|\($0.frame)"
        }.joined(separator: "; ")
        if elements.contains(where: { $0.identifier == "intel.fixture.failure" }) { break }
        let frames = identifiers.compactMap { identifier in
          elements.first { $0.identifier == identifier && $0.traits.contains(.button) && !$0.frame.isEmpty }?.frame
        }
        if frames.count == identifiers.count && frames == previous { return frames }
        previous = frames
        try await Task.sleep(for: .milliseconds(40))
      } while ContinuousClock.now < deadline
      XCTFail(
        "Expected stable offline controls \(identifiers) in a signed-out host (bounds=\(view.bounds) seen=\(lastSummary))"
      )
      return []
    }

    private func attach(_ view: UIView, name: String, frames: [CGRect]) throws {
      let format = UIGraphicsImageRendererFormat()
      format.scale = 1
      var rendered = false
      let image = UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { _ in
        rendered = view.drawHierarchy(in: view.bounds, afterScreenUpdates: true)
      }
      XCTAssertTrue(rendered)
      XCTAssertEqual(image.size, view.bounds.size)
      let screenshot = XCTAttachment(data: try XCTUnwrap(image.pngData()), uniformTypeIdentifier: "public.png")
      screenshot.name = name
      screenshot.lifetime = .keepAlways
      add(screenshot)
      let receipt = XCTAttachment(
        string: """
          viewport=\(view.bounds) horizontalSizeClass=\(view.traitCollection.horizontalSizeClass.rawValue)
          controls=\(frames) reduceTransparency=\(UIAccessibility.isReduceTransparencyEnabled)
          """
      )
      receipt.name = "\(name)-geometry"
      receipt.lifetime = .keepAlways
      add(receipt)
    }
  }
#endif
