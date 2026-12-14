#if os(iOS)
import SwiftUI
import Testing
import UIKit

@testable import Catbird

@Suite("Catbird segmented control")
@MainActor
struct CatbirdSegmentedControlTests {
  @Test("Hosts a bare system UISegmentedControl so iOS keeps its Liquid Glass lens thumb")
  func hostsBareSystemSegmentedControl() throws {
    guard #available(iOS 26.0, *) else { return }

    let fontManager = FontManager()
    let view = CatbirdSegmentedControlView(frame: CGRect(x: 0, y: 0, width: 358, height: 44))
    view.configure(
      titles: ProfileTab.userTabs.map(\.title),
      selectedIndex: 0,
      accessibilityIdentifier: "profileTabPicker",
      accessibilityLabel: "Profile sections",
      fontManager: fontManager
    )
    view.setNeedsLayout()
    view.layoutIfNeeded()

    // The selected segment rests on a translucent blended fill, which keeps the drag lens.
    // A background color or image would replace the lens thumb with a flat fill, and an
    // enclosing glass effect flattens it (glass on glass).
    let tint = try #require(view.segmentedControl.selectedSegmentTintColor)
    #expect(tint == CatbirdSegmentedControlView.selectedSegmentFill)
    var alpha: CGFloat = 1
    tint.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light)).getWhite(nil, alpha: &alpha)
    #expect(alpha < 1, "An opaque selected tint drops the system drag lens")
    #expect(view.segmentedControl.backgroundColor == nil)
    #expect(view.segmentedControl.backgroundImage(for: .normal, barMetrics: .default) == nil)
    #expect(view.segmentedControl.superview === view)
    #expect(!hasVisualEffectAncestor(view.segmentedControl))
    #expect(view.backgroundColor == .clear)
    #expect(!view.isOpaque)

    #expect(view.intrinsicContentSize.height >= ControlHeight.minHitTarget)
    #expect(view.bounds.height >= ControlHeight.minHitTarget)
    #expect(view.segmentedControl.accessibilityIdentifier == "profileTabPicker")
    #expect(view.segmentedControl.accessibilityLabel == "Profile sections")
  }

  @Test("Resolves segment titles through AppUIFont and refreshes on settings changes")
  func appliesAppTypographyAndRefreshes() throws {
    guard #available(iOS 26.0, *) else { return }

    let fontManager = FontManager()
    fontManager.fontStyle = "system"
    fontManager.fontSize = "default"
    fontManager.dynamicTypeEnabled = false

    let view = CatbirdSegmentedControlView()
    view.configure(
      titles: ProfileTab.userTabs.map(\.title),
      selectedIndex: 0,
      accessibilityIdentifier: "profileTabPicker",
      accessibilityLabel: "Profile sections",
      fontManager: fontManager
    )

    let normalAttrs = try #require(view.segmentedControl.titleTextAttributes(for: .normal))
    let selectedAttrs = try #require(view.segmentedControl.titleTextAttributes(for: .selected))
    let normalFont = try #require(normalAttrs[.font] as? UIFont)
    let selectedFont = try #require(selectedAttrs[.font] as? UIFont)
    // Title colors stay with the system so its contrast adaptation over glass keeps working.
    #expect(normalAttrs[.foregroundColor] == nil)
    #expect(selectedAttrs[.foregroundColor] == nil)
    #expect(abs(normalFont.pointSize - Typography.Size.subheadline) < 0.01)
    #expect(abs(selectedFont.pointSize - Typography.Size.subheadline) < 0.01)
    #expect(
      normalFont == AppUIFont.font(
        fontManager,
        size: Typography.Size.subheadline,
        weight: .medium,
        textStyle: .subheadline
      )
    )
    #expect(
      selectedFont == AppUIFont.font(
        fontManager,
        size: Typography.Size.subheadline,
        weight: .semibold,
        textStyle: .subheadline
      )
    )

    fontManager.fontStyle = "monospaced"
    fontManager.fontSize = "extraLarge"
    view.applyTypography(fontManager: fontManager)

    let updatedNormalFont = try #require(
      view.segmentedControl.titleTextAttributes(for: .normal)?[.font] as? UIFont
    )
    let updatedSelectedFont = try #require(
      view.segmentedControl.titleTextAttributes(for: .selected)?[.font] as? UIFont
    )
    #expect(updatedNormalFont.pointSize > normalFont.pointSize)
    #expect(updatedSelectedFont.pointSize > selectedFont.pointSize)
    #expect(updatedNormalFont.fontDescriptor.symbolicTraits.contains(.traitMonoSpace))
    #expect(view.intrinsicContentSize.height >= ControlHeight.minHitTarget)
  }

  @Test("Rebuilds segments for user and labeler profiles and maps hidden tabs to no segment")
  func userAndLabelerSegments() {
    guard #available(iOS 26.0, *) else { return }

    let view = CatbirdSegmentedControlView()
    let userTitles = ProfileTab.userTabs.map(\.title)
    view.configure(
      titles: userTitles,
      selectedIndex: 0,
      accessibilityIdentifier: "profileTabPicker",
      accessibilityLabel: "Profile sections"
    )
    #expect(view.segmentedControl.numberOfSegments == ProfileTab.userTabs.count)
    #expect(segmentTitles(of: view.segmentedControl) == userTitles)
    #expect(view.segmentedControl.selectedSegmentIndex == 0)

    view.configure(
      titles: userTitles,
      selectedIndex: 2,
      accessibilityIdentifier: "profileTabPicker",
      accessibilityLabel: "Profile sections"
    )
    #expect(view.currentTitles == userTitles)
    #expect(view.segmentedControl.selectedSegmentIndex == 2)

    let labelerTitles = ProfileTab.labelerTabs.map(\.title)
    view.configure(
      titles: labelerTitles,
      selectedIndex: 0,
      accessibilityIdentifier: "profileTabPicker",
      accessibilityLabel: "Profile sections"
    )
    #expect(view.segmentedControl.numberOfSegments == ProfileTab.labelerTabs.count)
    #expect(segmentTitles(of: view.segmentedControl) == labelerTitles)
    #expect(view.segmentedControl.selectedSegmentIndex == 0)

    // A tab reached from More (such as Likes) is not a segment, so nothing is selected.
    view.configure(
      titles: labelerTitles,
      selectedIndex: nil,
      accessibilityIdentifier: "profileTabPicker",
      accessibilityLabel: "Profile sections"
    )
    #expect(view.segmentedControl.selectedSegmentIndex == UISegmentedControl.noSegment)
  }

  @Test("Syncs selection both ways between UIKit and the SwiftUI binding")
  func bidirectionalSelectionSync() throws {
    guard #available(iOS 26.0, *) else { return }

    var selectedTab: ProfileTab = .posts
    let binding = Binding(get: { selectedTab }, set: { selectedTab = $0 })
    let segments = ProfileTab.userTabs.map {
      CatbirdSegmentedControl.Segment(value: $0, title: $0.title)
    }
    let fontManager = FontManager()
    let representable = CatbirdSegmentedControlRepresentable(
      segments: segments,
      selection: binding,
      accessibilityIdentifier: "profileTabPicker",
      accessibilityLabel: "Profile sections",
      fontManager: fontManager,
      typographyGeneration: fontManager.generation,
      dynamicTypeSize: .large,
      legibilityWeight: .regular
    )
    let coordinator = representable.makeCoordinator()
    let view = CatbirdSegmentedControlView()
    coordinator.container = view
    view.segmentedControl.addTarget(
      coordinator,
      action: #selector(CatbirdSegmentedControlRepresentable<ProfileTab>.Coordinator.valueChanged(_:)),
      for: .valueChanged
    )

    view.configure(
      titles: segments.map(\.title),
      selectedIndex: segments.firstIndex(where: { $0.value == selectedTab }),
      accessibilityIdentifier: "profileTabPicker",
      accessibilityLabel: "Profile sections",
      fontManager: fontManager
    )
    #expect(view.segmentedControl.selectedSegmentIndex == 0)

    let mediaIndex = try #require(segments.firstIndex(where: { $0.value == .media }))
    view.configure(
      titles: segments.map(\.title),
      selectedIndex: mediaIndex,
      accessibilityIdentifier: "profileTabPicker",
      accessibilityLabel: "Profile sections",
      fontManager: fontManager
    )
    #expect(view.segmentedControl.selectedSegmentIndex == mediaIndex)
    #expect(selectedTab == .posts)

    let repliesIndex = try #require(segments.firstIndex(where: { $0.value == .replies }))
    view.segmentedControl.selectedSegmentIndex = repliesIndex
    view.segmentedControl.sendActions(for: .valueChanged)
    #expect(selectedTab == .replies)

    let moreIndex = try #require(segments.firstIndex(where: { $0.value == .more }))
    view.segmentedControl.selectedSegmentIndex = moreIndex
    view.segmentedControl.sendActions(for: .valueChanged)
    #expect(selectedTab == .more)
  }

  @Test("ProfileTabSelector renders the system segmented control and follows FontManager")
  func profileTabSelectorUsesSystemSegmentedControl() async throws {
    guard #available(iOS 26.0, *) else { return }

    let fontManager = FontManager()
    fontManager.fontStyle = "system"
    fontManager.fontSize = "default"
    fontManager.dynamicTypeEnabled = false

    var selectedTab: ProfileTab = .posts
      var path = CatbirdNavigationPath()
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

    let control = try #require(findSubview(ofType: CatbirdSegmentedControlView.self, in: host.view))
    #expect(control.segmentedControl.numberOfSegments == ProfileTab.userTabs.count)
    #expect(control.segmentedControl.selectedSegmentIndex == 0)
    #expect(control.segmentedControl.accessibilityIdentifier == "profileTabPicker")
    #expect(control.segmentedControl.accessibilityLabel == "Profile sections")
    #expect(control.bounds.height >= ControlHeight.minHitTarget)
    #expect(!hasVisualEffectAncestor(control.segmentedControl))

    fontManager.fontStyle = "monospaced"
    fontManager.fontSize = "large"
    try await Task.sleep(for: .milliseconds(50))
    host.view.layoutIfNeeded()
    let liveFont = try #require(
      control.segmentedControl.titleTextAttributes(for: .normal)?[.font] as? UIFont
    )
    #expect(liveFont.fontDescriptor.symbolicTraits.contains(.traitMonoSpace))
    #expect(liveFont.pointSize > Typography.Size.subheadline)

    control.segmentedControl.selectedSegmentIndex = 1
    control.segmentedControl.sendActions(for: .valueChanged)
    #expect(selectedTab == .replies)

    // Capture light and dark renders so the system control can be inspected visually.
    fontManager.fontStyle = "system"
    fontManager.fontSize = "default"
    selectedTab = .posts
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    for (style, name) in [
      (UIUserInterfaceStyle.light, "profile-segmented-tabs-light.png"),
      (.dark, "profile-segmented-tabs-dark.png"),
    ] {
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

    // Switching to a labeler profile rebuilds the segments in place.
    selectedTab = .labelerInfo
    host.rootView = ProfileTabSelector(
      path: Binding(get: { path }, set: { path = $0 }),
      selectedTab: Binding(get: { selectedTab }, set: { selectedTab = $0 }),
      isLabeler: true
    )
    .environment(\.fontManager, fontManager)
    host.view.setNeedsLayout()
    host.view.layoutIfNeeded()
    try await Task.sleep(for: .milliseconds(50))
    host.view.layoutIfNeeded()

    let labelerControl = try #require(findSubview(ofType: CatbirdSegmentedControlView.self, in: host.view))
    #expect(labelerControl.segmentedControl.numberOfSegments == ProfileTab.labelerTabs.count)
    #expect(labelerControl.segmentedControl.selectedSegmentIndex == 0)
  }

  // MARK: - Helpers

  private func segmentTitles(of control: UISegmentedControl) -> [String] {
    (0..<control.numberOfSegments).compactMap { control.titleForSegment(at: $0) }
  }

  private func hasVisualEffectAncestor(_ view: UIView) -> Bool {
    var current = view.superview
    while let candidate = current {
      if candidate is UIVisualEffectView {
        return true
      }
      current = candidate.superview
    }
    return false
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
