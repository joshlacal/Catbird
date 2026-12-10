#if os(iOS)
import SwiftUI
import Testing
import UIKit

@testable import Catbird

@Suite("Floating glass segmented control")
@MainActor
struct FloatingGlassSegmentedControlTests {
  @Test("Uses concentric 4pt inset inside 44pt capsule for a 36pt sliding pill")
  func concentricGeometryMetrics() {
    guard #available(iOS 26.0, *) else { return }

    #expect(FloatingGlassSegmentedControl<ProfileTab>.pillInset == Space.xs)
    #expect(FloatingGlassSegmentedControl<ProfileTab>.barMinHeight == ControlHeight.minHitTarget)
    #expect(FloatingGlassSegmentedControl<ProfileTab>.innerPillMinHeight == 36)
  }

  @Test("Uses opaque card fallback only in True Black or Reduce Transparency")
  func opaqueFallbackPolicy() {
    guard #available(iOS 26.0, *) else { return }

    #expect(
      !FloatingGlassSegmentedControl<ProfileTab>.usesOpaqueSelectionFallback(
        isTrueBlack: false,
        reduceTransparency: false
      )
    )
    #expect(
      FloatingGlassSegmentedControl<ProfileTab>.usesOpaqueSelectionFallback(
        isTrueBlack: true,
        reduceTransparency: false
      )
    )
    #expect(
      FloatingGlassSegmentedControl<ProfileTab>.usesOpaqueSelectionFallback(
        isTrueBlack: false,
        reduceTransparency: true
      )
    )
    #expect(
      FloatingGlassSegmentedControl<ProfileTab>.usesOpaqueSelectionFallback(
        isTrueBlack: true,
        reduceTransparency: true
      )
    )
  }

  @Test("ProfileTabSelector renders pure SwiftUI Liquid Glass bar without nested UISegmentedControl")
  func profileTabSelectorRendersWithoutNestedUISegmentedControl() async throws {
    guard #available(iOS 26.0, *) else { return }

    let fontManager = FontManager()
    fontManager.fontStyle = "system"
    fontManager.fontSize = "default"
    fontManager.dynamicTypeEnabled = false

    var selectedTab: ProfileTab = .posts
    var path = NavigationPath()
    let host = UIHostingController(
      rootView: ProfileTabSelector(
        path: Binding(get: { path }, set: { path = $0 }),
        selectedTab: Binding(get: { selectedTab }, set: { selectedTab = $0 }),
        isLabeler: false
      )
      .environment(\.fontManager, fontManager)
    )
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 200))
    window.rootViewController = host
    window.isHidden = false
    defer { window.isHidden = true }

    host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 64)
    host.view.setNeedsLayout()
    host.view.layoutIfNeeded()
    try await Task.sleep(for: .milliseconds(50))
    host.view.layoutIfNeeded()

    // WWDC25 219: never wrap native UISegmentedControl inside Liquid Glass.
    #expect(findSubview(ofType: UISegmentedControl.self, in: host.view) == nil)
    let fitted = host.sizeThatFits(in: CGSize(width: 358, height: UIView.layoutFittingExpandedSize.height))
    #expect(fitted.height >= ControlHeight.minHitTarget)

    // Supports switching selection externally including tabs outside the visible bar (.likes from More).
    selectedTab = .likes
    host.rootView = ProfileTabSelector(
      path: Binding(get: { path }, set: { path = $0 }),
      selectedTab: Binding(get: { selectedTab }, set: { selectedTab = $0 }),
      isLabeler: false
    )
    .environment(\.fontManager, fontManager)
    host.view.setNeedsLayout()
    host.view.layoutIfNeeded()
    try await Task.sleep(for: .milliseconds(30))
    #expect(findSubview(ofType: UISegmentedControl.self, in: host.view) == nil)

    // Supports switching to a labeler profile dynamically.
    selectedTab = .labelerInfo
    host.rootView = ProfileTabSelector(
      path: Binding(get: { path }, set: { path = $0 }),
      selectedTab: Binding(get: { selectedTab }, set: { selectedTab = $0 }),
      isLabeler: true
    )
    .environment(\.fontManager, fontManager)
    host.view.setNeedsLayout()
    host.view.layoutIfNeeded()
    try await Task.sleep(for: .milliseconds(30))
    #expect(findSubview(ofType: UISegmentedControl.self, in: host.view) == nil)

    // Live FontManager updates grow the intrinsic height cleanly when font scale increases.
    fontManager.fontStyle = "monospaced"
    fontManager.fontSize = "extraLarge"
    try await Task.sleep(for: .milliseconds(50))
    host.view.layoutIfNeeded()
    let expandedFitted = host.sizeThatFits(in: CGSize(width: 358, height: UIView.layoutFittingExpandedSize.height))
    #expect(expandedFitted.height >= ControlHeight.minHitTarget)

    // Capture Light and Dark rendered snapshots so the inset vibrant selection pill can be inspected visually.
    fontManager.fontStyle = "system"
    fontManager.fontSize = "default"
    selectedTab = .posts
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    for (style, name) in [(UIUserInterfaceStyle.light, "profile-glass-tabs-light.png"), (.dark, "profile-glass-tabs-dark.png")] {
      let renderWindow = UIWindow(windowScene: scene)
      renderWindow.frame = CGRect(x: 0, y: 0, width: 390, height: 140)
      renderWindow.overrideUserInterfaceStyle = style
      let previewHost = UIHostingController(
        rootView: ProfileTabSelector(
          path: Binding(get: { path }, set: { path = $0 }),
          selectedTab: Binding(get: { selectedTab }, set: { selectedTab = $0 }),
          isLabeler: false
        )
        .padding(.horizontal, Space.lg)
        .padding(.vertical, Space.md)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(style == .dark ? CatbirdSRGBColor.dimBackground.swiftUIColor : Color.systemBackground)
        .environment(\.fontManager, fontManager)
      )
      renderWindow.rootViewController = previewHost
      renderWindow.isHidden = false
      defer {
        renderWindow.isHidden = true
        renderWindow.rootViewController = nil
      }
      renderWindow.layoutIfNeeded()
      try await Task.sleep(for: .milliseconds(120))
      let renderer = UIGraphicsImageRenderer(bounds: renderWindow.bounds)
      let png = renderer.image { _ in
        _ = renderWindow.drawHierarchy(in: renderWindow.bounds, afterScreenUpdates: true)
      }.pngData() ?? Data()
      Attachment.record(png, named: name)
    }
  }

  private func findSubview<T: UIView>(ofType type: T.Type, in root: UIView) -> T? {
    if let match = root as? T {
      return match
    }
    for subview in root.subviews {
      if let found = findSubview(ofType: type, in: subview) {
        return found
      }
    }
    return nil
  }
}
#endif
