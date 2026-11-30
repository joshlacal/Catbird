import SwiftUI
import Testing
import UIKit
@testable import Catbird

@Suite("Thread compose prompt layout")
@MainActor
struct ThreadComposePromptLayoutTests {
  @Test("Quick reply host uses its intrinsic content height")
  func quickReplyHostUsesIntrinsicContentHeight() {
    let hostingController = ThreadViewController.makeComposePromptHostingController(
      rootView: AnyView(Text("Write your reply"))
    )

    #expect(hostingController.sizingOptions.contains(.intrinsicContentSize))
    #expect(hostingController.view.contentHuggingPriority(for: .vertical) == .required)
    #expect(hostingController.view.contentCompressionResistancePriority(for: .vertical) == .required)
    #expect(hostingController.safeAreaRegions.isEmpty)
  }

  /// The prompt only opens the composer sheet, so it must follow neither the
  /// keyboard guide nor the safe-area guide directly: its bottom edge is pinned to
  /// the view's bottom and offset to the tab bar's top edge.
  @Test("Prompt is pinned to the view bottom, not a layout guide")
  func promptPinsToViewBottom() {
    let view = UIView()
    let container = UIView()
    view.addSubview(container)
    let constraint = ThreadViewController.makeComposePromptBottomConstraint(container: container, in: view)
    #expect(constraint.firstItem === container)
    #expect(constraint.firstAttribute == .bottom)
    #expect(constraint.secondItem === view)
    #expect(constraint.secondAttribute == .bottom)
    #expect(constraint.relation == .equal)
  }

  @Test("A bottom tab bar sets the inset even when the safe area is too tall")
  func insetFollowsTabBarOverInflatedSafeArea() {
    let bounds = CGRect(x: 0, y: 0, width: 430, height: 932)
    let tabBar = CGRect(x: 0, y: 932 - 83, width: 430, height: 83)
    // The bad state seen on device: the safe area counts the 49pt bar twice.
    let inset = ThreadViewController.composePromptBottomInset(
      viewBounds: bounds, safeAreaBottom: 83 + 49, tabBarFrame: tabBar, minimumInset: 34)
    #expect(inset == 83)
    let normal = ThreadViewController.composePromptBottomInset(
      viewBounds: bounds, safeAreaBottom: 83, tabBarFrame: tabBar, minimumInset: 34)
    #expect(normal == 83)
    // If the tab bar frame were the tall one, the safe area still wins.
    let tallBar = CGRect(x: 0, y: 932 - 132, width: 430, height: 132)
    let tallBarInset = ThreadViewController.composePromptBottomInset(
      viewBounds: bounds, safeAreaBottom: 83, tabBarFrame: tallBar, minimumInset: 34)
    #expect(tallBarInset == 83)
  }

  @Test("A floating tab bar that stops short of the bottom edge still sets the inset")
  func insetFollowsFloatingTabBar() {
    let bounds = CGRect(x: 0, y: 0, width: 430, height: 932)
    let platter = CGRect(x: 16, y: 849, width: 398, height: 62)
    let inset = ThreadViewController.composePromptBottomInset(
      viewBounds: bounds, safeAreaBottom: 140, tabBarFrame: platter, minimumInset: 34)
    #expect(inset == 83)
  }

  @Test("Without a bottom tab bar the inset falls back to the safe area")
  func insetFallsBackToSafeArea() {
    let bounds = CGRect(x: 0, y: 0, width: 430, height: 932)
    #expect(ThreadViewController.composePromptBottomInset(
      viewBounds: bounds, safeAreaBottom: 34, tabBarFrame: nil, minimumInset: 34) == 34)
    // iPad shows its tab bar at the top.
    let topBar = CGRect(x: 200, y: 24, width: 400, height: 50)
    #expect(ThreadViewController.composePromptBottomInset(
      viewBounds: bounds, safeAreaBottom: 20, tabBarFrame: topBar, minimumInset: 20) == 20)
    // A bar slid fully off screen covers nothing.
    let offscreen = CGRect(x: 0, y: 940, width: 430, height: 83)
    #expect(ThreadViewController.composePromptBottomInset(
      viewBounds: bounds, safeAreaBottom: 34, tabBarFrame: offscreen, minimumInset: 34) == 34)
    #expect(ThreadViewController.composePromptBottomInset(
      viewBounds: bounds, safeAreaBottom: 34, tabBarFrame: CGRect.zero, minimumInset: 34) == 34)
  }

  @Test("The prompt never rests inside the home indicator area")
  func insetKeepsHomeIndicatorClear() {
    let bounds = CGRect(x: 0, y: 0, width: 430, height: 932)
    // A tab bar mid-slide that only covers the bottom 10pt.
    let sliding = CGRect(x: 0, y: 922, width: 430, height: 83)
    #expect(ThreadViewController.composePromptBottomInset(
      viewBounds: bounds, safeAreaBottom: 83, tabBarFrame: sliding, minimumInset: 34) == 34)
  }

  @Test("Reply content resists a full-screen vertical proposal and still wraps")
  func promptKeepsNaturalHeight() {
    let host = ThreadViewController.makeComposePromptHostingController(
      rootView: AnyView(
        Text("Write your reply with enough text to wrap at a narrow width")
          .font(.body)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(16)
      )
    )
    let wide = host.sizeThatFits(in: CGSize(width: 390, height: 800))
    let narrow = host.sizeThatFits(in: CGSize(width: 180, height: 800))
    #expect(wide.height < 200)
    #expect(narrow.height > wide.height)
    #expect(narrow.height < 400)
  }

  /// With no tab bar the thread controller rests the prompt on the bottom safe
  /// area, which already sits above the home indicator. When the bottom safe
  /// area grows (tab bar settling after a push, minimised tab bar expanding), the
  /// host's old frame briefly overlaps the new safe area. The host must not turn
  /// that transient overlap into extra height, or the capsule floats above an empty
  /// band until another layout happens to shrink it again.
  @Test("Prompt stays on the tab bar edge when the bottom safe area grows")
  func promptIgnoresBottomSafeAreaGrowth() async throws {
    let scene = try #require(UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
    let parent = UIViewController()
    window.rootViewController = parent
    window.isHidden = false
    defer { window.isHidden = true }

    let container = UIView()
    container.translatesAutoresizingMaskIntoConstraints = false
    parent.view.addSubview(container)
    let bottomConstraint = ThreadViewController.makeComposePromptBottomConstraint(
      container: container, in: parent.view)
    // No tab bar here, so the controller would follow the safe area.
    func placeBottom() {
      bottomConstraint.constant = -ThreadViewController.composePromptBottomInset(
        viewBounds: parent.view.bounds,
        safeAreaBottom: parent.view.safeAreaInsets.bottom,
        tabBarFrame: nil,
        minimumInset: 0)
    }
    let host = ThreadViewController.makeComposePromptHostingController(
      rootView: AnyView(
        Text("Write your reply")
          .padding(.vertical, 8)
          .frame(minHeight: 44)
          .frame(maxWidth: .infinity)
          .padding(.vertical, 8)
      )
    )
    host.view.translatesAutoresizingMaskIntoConstraints = false
    host.view.backgroundColor = .clear
    parent.addChild(host)
    container.addSubview(host.view)
    NSLayoutConstraint.activate([
      container.leadingAnchor.constraint(equalTo: parent.view.safeAreaLayoutGuide.leadingAnchor),
      container.trailingAnchor.constraint(equalTo: parent.view.safeAreaLayoutGuide.trailingAnchor),
      bottomConstraint,
      host.view.topAnchor.constraint(equalTo: container.topAnchor),
      host.view.leadingAnchor.constraint(equalTo: container.leadingAnchor),
      host.view.trailingAnchor.constraint(equalTo: container.trailingAnchor),
      host.view.bottomAnchor.constraint(equalTo: container.bottomAnchor)
    ])
    host.didMove(toParent: parent)

    func settle() async {
      for _ in 0..<6 {
        placeBottom()
        parent.view.setNeedsLayout()
        parent.view.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(16))
      }
    }

    await settle()
    let restingHeight = host.view.frame.height
    #expect(restingHeight > 0 && restingHeight < 120)

    for bottom in [CGFloat(49), 100, 0, 100] {
      parent.additionalSafeAreaInsets.bottom = bottom
      parent.view.layoutIfNeeded()
      placeBottom()
      parent.view.layoutIfNeeded()
      // The first pass after the change is where a stale overlap would be absorbed.
      #expect(abs(host.view.frame.height - restingHeight) < 0.5,
              "bottom=\(bottom) first-pass height \(host.view.frame.height) vs \(restingHeight)")
      await settle()
      let safeBottom = parent.view.safeAreaLayoutGuide.layoutFrame.maxY
      let hostBottom = host.view.convert(host.view.bounds, to: parent.view).maxY
      #expect(abs(host.view.frame.height - restingHeight) < 0.5,
              "bottom=\(bottom) settled height \(host.view.frame.height) vs \(restingHeight)")
      #expect(abs(hostBottom - safeBottom) < 0.5)
    }
  }

  /// Positioning is UIKit's job: the controller rests the prompt container on the
  /// tab bar's edge, which already clears the home indicator. If the
  /// hosted SwiftUI view also honours safe-area insets, any layout in which the
  /// host overlaps the bottom inset (a frame computed before the inset settled, a
  /// tab-bar or window geometry change, an interrupted transition) adds that inset
  /// a second time as empty space under the capsule.
  @Test("Prompt height does not depend on overlapping the bottom safe area")
  func promptHeightIgnoresSafeAreaOverlap() async throws {
    let scene = try #require(UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }.first)
    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(x: 0, y: 0, width: 402, height: 874)
    let parent = UIViewController()
    parent.additionalSafeAreaInsets.bottom = 83
    window.rootViewController = parent
    window.isHidden = false
    defer { window.isHidden = true }

    let host = ThreadViewController.makeComposePromptHostingController(
      rootView: AnyView(Text("Write your reply").padding(.vertical, 8).frame(minHeight: 44)
        .frame(maxWidth: .infinity).padding(.vertical, 8))
    )
    host.view.translatesAutoresizingMaskIntoConstraints = false
    parent.addChild(host)
    parent.view.addSubview(host.view)
    let clear = host.view.bottomAnchor.constraint(equalTo: parent.view.safeAreaLayoutGuide.bottomAnchor)
    let overlapping = host.view.bottomAnchor.constraint(equalTo: parent.view.bottomAnchor)
    NSLayoutConstraint.activate([
      host.view.leadingAnchor.constraint(equalTo: parent.view.leadingAnchor),
      host.view.trailingAnchor.constraint(equalTo: parent.view.trailingAnchor),
      clear
    ])
    host.didMove(toParent: parent)

    func settle() async {
      for _ in 0..<4 {
        parent.view.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(16))
      }
    }
    await settle()
    let natural = host.view.frame.height

    clear.isActive = false
    overlapping.isActive = true
    await settle()
    #expect(abs(host.view.frame.height - natural) < 0.5,
            "overlapping host grew from \(natural) to \(host.view.frame.height)")

    overlapping.isActive = false
    clear.isActive = true
    await settle()
    #expect(abs(host.view.frame.height - natural) < 0.5)
  }
}
