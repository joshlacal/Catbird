#if os(iOS) && compiler(>=6.2)
import SwiftUI
import Testing
import UIKit

@testable import Catbird

@Suite("Floating glass segmented control")
@MainActor
struct FloatingGlassSegmentedControlTests {
  @Test("Builds interactive Liquid Glass capsule preserving native sliding thumb and >= 44pt hit target")
  func liquidGlassCapsuleConfigurationAndHeight() throws {
    guard #available(iOS 26.0, *) else { return }

    let view = FloatingGlassSegmentedControlView(frame: CGRect(x: 0, y: 0, width: 358, height: 44))
    view.configure(
      titles: ProfileTab.userTabs.map(\.title),
      selectedIndex: 0,
      accessibilityIdentifier: "profileTabPicker",
      accessibilityLabel: "Profile sections"
    )
    view.setNeedsLayout()
    view.layoutIfNeeded()

    let glassEffect = try #require(view.glassView.effect as? UIGlassEffect)
    #expect(glassEffect.isInteractive)
    #expect(view.glassView.cornerConfiguration == .capsule())
    #expect(!view.glassView.clipsToBounds)
    #expect(view.backgroundColor == .clear)
    #expect(!view.isOpaque)

    // Leave segmented control background and images unset so iOS 26/27 keeps its native
    // sliding capsule thumb, contrast adaptation, and Reduce Transparency behavior.
    #expect(view.segmentedControl.backgroundColor == nil)
    #expect(view.segmentedControl.backgroundImage(for: .normal, barMetrics: .default) == nil)
    #expect(view.segmentedControl.superview === view.glassView.contentView)

    #expect(view.intrinsicContentSize.height >= ControlHeight.minHitTarget)
    #expect(view.bounds.height >= ControlHeight.minHitTarget)
    #expect(view.segmentedControl.accessibilityIdentifier == "profileTabPicker")
    #expect(view.segmentedControl.accessibilityLabel == "Profile sections")
  }

  @Test("Creates user and labeler segments and updates dynamically when profile type changes")
  func userAndLabelerSegmentCreation() {
    guard #available(iOS 26.0, *) else { return }

    let view = FloatingGlassSegmentedControlView()
    let userTitles = ProfileTab.userTabs.map(\.title)
    view.configure(
      titles: userTitles,
      selectedIndex: 0,
      accessibilityIdentifier: "profileTabPicker",
      accessibilityLabel: "Profile sections"
    )

    #expect(view.segmentedControl.numberOfSegments == ProfileTab.userTabs.count)
    #expect((0..<view.segmentedControl.numberOfSegments).compactMap { view.segmentedControl.titleForSegment(at: $0) } == userTitles)
    #expect(view.segmentedControl.selectedSegmentIndex == 0)

    // Re-configuring with identical titles preserves segments and updates selection only.
    view.configure(
      titles: userTitles,
      selectedIndex: 2,
      accessibilityIdentifier: "profileTabPicker",
      accessibilityLabel: "Profile sections"
    )
    #expect(view.currentTitles == userTitles)
    #expect(view.segmentedControl.selectedSegmentIndex == 2)

    // Switching to a labeler replaces segments cleanly without crashing or leaving stale items.
    let labelerTitles = ProfileTab.labelerTabs.map(\.title)
    view.configure(
      titles: labelerTitles,
      selectedIndex: 0,
      accessibilityIdentifier: "profileTabPicker",
      accessibilityLabel: "Profile sections"
    )

    #expect(view.segmentedControl.numberOfSegments == ProfileTab.labelerTabs.count)
    #expect((0..<view.segmentedControl.numberOfSegments).compactMap { view.segmentedControl.titleForSegment(at: $0) } == labelerTitles)
    #expect(view.segmentedControl.selectedSegmentIndex == 0)

    // A selection outside the visible tabs (e.g., .likes from More) maps to noSegment.
    view.configure(
      titles: labelerTitles,
      selectedIndex: nil,
      accessibilityIdentifier: "profileTabPicker",
      accessibilityLabel: "Profile sections"
    )
    #expect(view.segmentedControl.selectedSegmentIndex == UISegmentedControl.noSegment)
  }

  @Test("Syncs selection bidirectionally between UIKit and SwiftUI bindings")
  func bidirectionalSelectionSync() throws {
    guard #available(iOS 26.0, *) else { return }

    var selectedTab: ProfileTab = .posts
    let binding = Binding(get: { selectedTab }, set: { selectedTab = $0 })
    let segments = ProfileTab.userTabs.map {
      FloatingGlassSegmentedControl.Segment(value: $0, title: $0.title)
    }

    let representable = FloatingGlassSegmentedControl(
      segments: segments,
      selection: binding,
      accessibilityIdentifier: "profileTabPicker",
      accessibilityLabel: "Profile sections"
    )
    let coordinator = representable.makeCoordinator()
    let view = FloatingGlassSegmentedControlView()
    coordinator.container = view
    view.segmentedControl.addTarget(
      coordinator,
      action: #selector(FloatingGlassSegmentedControl<ProfileTab>.Coordinator.valueChanged(_:)),
      for: .valueChanged
    )

    // SwiftUI -> UIKit
    view.configure(
      titles: segments.map(\.title),
      selectedIndex: segments.firstIndex(where: { $0.value == selectedTab }),
      accessibilityIdentifier: "profileTabPicker",
      accessibilityLabel: "Profile sections"
    )
    #expect(view.segmentedControl.selectedSegmentIndex == 0)

    selectedTab = .media
    let mediaIndex = try #require(segments.firstIndex(where: { $0.value == .media }))
    view.configure(
      titles: segments.map(\.title),
      selectedIndex: mediaIndex,
      accessibilityIdentifier: "profileTabPicker",
      accessibilityLabel: "Profile sections"
    )
    #expect(view.segmentedControl.selectedSegmentIndex == mediaIndex)

    // UIKit -> SwiftUI
    let repliesIndex = try #require(segments.firstIndex(where: { $0.value == .replies }))
    view.segmentedControl.selectedSegmentIndex = repliesIndex
    view.segmentedControl.sendActions(for: .valueChanged)
    #expect(selectedTab == .replies)

    // More segment UIKit -> SwiftUI
    let moreIndex = try #require(segments.firstIndex(where: { $0.value == .more }))
    view.segmentedControl.selectedSegmentIndex = moreIndex
    view.segmentedControl.sendActions(for: .valueChanged)
    #expect(selectedTab == .more)
  }

  @Test("ProfileTabSelector hosts FloatingGlassSegmentedControl with >= 44pt height on iOS 26+")
  func profileTabSelectorHostsFloatingGlassControl() async throws {
    guard #available(iOS 26.0, *) else { return }

    var selectedTab: ProfileTab = .posts
    var path = NavigationPath()
    let host = UIHostingController(
      rootView: ProfileTabSelector(
        path: Binding(get: { path }, set: { path = $0 }),
        selectedTab: Binding(get: { selectedTab }, set: { selectedTab = $0 }),
        isLabeler: false
      )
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

    let glassControl = try #require(findSubview(ofType: FloatingGlassSegmentedControlView.self, in: host.view))
    #expect(glassControl.segmentedControl.numberOfSegments == ProfileTab.userTabs.count)
    #expect(glassControl.segmentedControl.selectedSegmentIndex == 0)
    #expect(glassControl.segmentedControl.accessibilityIdentifier == "profileTabPicker")
    #expect(glassControl.segmentedControl.accessibilityLabel == "Profile sections")
    #expect(glassControl.bounds.height >= ControlHeight.minHitTarget)

    // Simulate user tapping Replies inside hosted ProfileTabSelector
    glassControl.segmentedControl.selectedSegmentIndex = 1
    glassControl.segmentedControl.sendActions(for: .valueChanged)
    #expect(selectedTab == .replies)

    // Switch hosted rootView to a labeler profile and verify dynamic segment sync
    selectedTab = .labelerInfo
    host.rootView = ProfileTabSelector(
      path: Binding(get: { path }, set: { path = $0 }),
      selectedTab: Binding(get: { selectedTab }, set: { selectedTab = $0 }),
      isLabeler: true
    )
    host.view.setNeedsLayout()
    host.view.layoutIfNeeded()
    try await Task.sleep(for: .milliseconds(50))
    host.view.layoutIfNeeded()

    let updatedControl = try #require(findSubview(ofType: FloatingGlassSegmentedControlView.self, in: host.view))
    #expect(updatedControl.segmentedControl.numberOfSegments == ProfileTab.labelerTabs.count)
    #expect(updatedControl.segmentedControl.selectedSegmentIndex == 0)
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
