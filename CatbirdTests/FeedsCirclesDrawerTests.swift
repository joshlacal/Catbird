import CoreGraphics
import Foundation
import SwiftUI
import Testing

@testable import Catbird

#if os(iOS)
import UIKit
import Vision
#endif

@Suite("Feeds drawer Circles companion tile & visibility policy")
struct FeedsCirclesDrawerTests {
  // MARK: - Preference Constants & Persistence

  @Test("Shared preference key and default value remain stable across drawer and Settings")
  func preferenceKeyAndDefaultAreStable() throws {
    #expect(FeedsDrawerPreferences.showCirclesEntryKey == "feedsStartPage.showCirclesEntry")
    #expect(FeedsDrawerPreferences.defaultShowCirclesEntry == true)

    let suiteName = "blue.catbird.tests.feeds-circles.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    #expect(defaults.object(forKey: FeedsDrawerPreferences.showCirclesEntryKey) == nil)
    defaults.set(false, forKey: FeedsDrawerPreferences.showCirclesEntryKey)
    #expect(defaults.bool(forKey: FeedsDrawerPreferences.showCirclesEntryKey) == false)
    defaults.set(true, forKey: FeedsDrawerPreferences.showCirclesEntryKey)
    #expect(defaults.bool(forKey: FeedsDrawerPreferences.showCirclesEntryKey) == true)
  }

  // MARK: - Visibility Gating Matrix

  @Test("Visibility gating enforces circlesOffered x showCirclesEntry x isEditingFeeds matrix")
  func visibilityGatingMatrix() {
    let standardWidth: CGFloat = 393

    // When Circles is not available/offered on this account, every surface stays hidden.
    for showCirclesEntry in [false, true] {
      for isEditingFeeds in [false, true] {
        for isAX in [false, true] {
          let mode = FeedsDrawerCirclesPolicy.displayMode(
            isCirclesAvailable: false,
            showCirclesEntry: showCirclesEntry,
            isEditingFeeds: isEditingFeeds,
            isAccessibilityDynamicType: isAX,
            drawerWidth: standardWidth
          )
          #expect(mode == .hidden)
        }
      }
    }
    #expect(FeedsDrawerCirclesPolicy.showsSettingsToggle(isCirclesAvailable: false) == false)

    // When Circles is available/offered, user preference and edit mode control drawer chrome.
    #expect(FeedsDrawerCirclesPolicy.showsSettingsToggle(isCirclesAvailable: true) == true)
    #expect(
      FeedsDrawerCirclesPolicy.displayMode(
        isCirclesAvailable: true,
        showCirclesEntry: true,
        isEditingFeeds: false,
        isAccessibilityDynamicType: false,
        drawerWidth: standardWidth
      ) == .entry(.companionTile)
    )
    #expect(
      FeedsDrawerCirclesPolicy.displayMode(
        isCirclesAvailable: true,
        showCirclesEntry: true,
        isEditingFeeds: true,
        isAccessibilityDynamicType: false,
        drawerWidth: standardWidth
      ) == .entry(.companionTile)
    )
    #expect(
      FeedsDrawerCirclesPolicy.displayMode(
        isCirclesAvailable: true,
        showCirclesEntry: false,
        isEditingFeeds: false,
        isAccessibilityDynamicType: false,
        drawerWidth: standardWidth
      ) == .hidden
    )
    #expect(
      FeedsDrawerCirclesPolicy.displayMode(
        isCirclesAvailable: true,
        showCirclesEntry: false,
        isEditingFeeds: true,
        isAccessibilityDynamicType: false,
        drawerWidth: standardWidth
      ) == .editModeRestorePill
    )
  }

  // MARK: - Compact vs Stacked Accessibility Layout Rules

  @Test("Stacks into compact 44pt capsule under Accessibility Dynamic Type or drawer width < 320pt")
  func layoutSelectionThresholds() {
    // Narrow drawer widths stack below Default Feed.
    for width: CGFloat in [240, 280, 319, 319.5] {
      #expect(
        FeedsDrawerCirclesPolicy.usesStackedLayout(
          isAccessibilityDynamicType: false,
          drawerWidth: width
        ) == true
      )
      #expect(
        FeedsDrawerCirclesPolicy.displayMode(
          isCirclesAvailable: true,
          showCirclesEntry: true,
          isEditingFeeds: false,
          isAccessibilityDynamicType: false,
          drawerWidth: width
        ) == .entry(.stackedCapsule)
      )
    }

    // Widths >= 320pt pair side-by-side at non-accessibility Dynamic Type sizes.
    for width: CGFloat in [320, 360, 393, 430, 768] {
      #expect(
        FeedsDrawerCirclesPolicy.usesStackedLayout(
          isAccessibilityDynamicType: false,
          drawerWidth: width
        ) == false
      )
      #expect(
        FeedsDrawerCirclesPolicy.displayMode(
          isCirclesAvailable: true,
          showCirclesEntry: true,
          isEditingFeeds: false,
          isAccessibilityDynamicType: false,
          drawerWidth: width
        ) == .entry(.companionTile)
      )
    }

    // Unmeasured or non-finite width avoids flashing stacked layout on first pass.
    for unmeasured: CGFloat in [0, -10, .nan, .infinity] {
      #expect(
        FeedsDrawerCirclesPolicy.usesStackedLayout(
          isAccessibilityDynamicType: false,
          drawerWidth: unmeasured
        ) == false
      )
    }

    // Accessibility Dynamic Type always stacks regardless of width.
    for width: CGFloat in [0, 280, 320, 393, 430, 768] {
      #expect(
        FeedsDrawerCirclesPolicy.usesStackedLayout(
          isAccessibilityDynamicType: true,
          drawerWidth: width
        ) == true
      )
      #expect(
        FeedsDrawerCirclesPolicy.displayMode(
          isCirclesAvailable: true,
          showCirclesEntry: true,
          isEditingFeeds: false,
          isAccessibilityDynamicType: true,
          drawerWidth: width
        ) == .entry(.stackedCapsule)
      )
    }
  }

  // MARK: - Hide & Restore State Transitions

  @Test("Hide and restore transitions work cleanly across context menu, edit mode, and Settings")
  func hideAndRestoreStateTransitions() {
    var showCirclesEntry = FeedsDrawerPreferences.defaultShowCirclesEntry
    var isEditingFeeds = false
    let width: CGFloat = 393

    func currentMode(circlesAvailable: Bool = true) -> FeedsDrawerCirclesDisplayMode {
      FeedsDrawerCirclesPolicy.displayMode(
        isCirclesAvailable: circlesAvailable,
        showCirclesEntry: showCirclesEntry,
        isEditingFeeds: isEditingFeeds,
        isAccessibilityDynamicType: false,
        drawerWidth: width
      )
    }

    // 1. Default state: visible companion tile beside Default Feed.
    #expect(currentMode() == .entry(.companionTile))

    // 2. Context menu "Hide Circles": hides immediately, Default Feed expands full-width.
    showCirclesEntry = false
    #expect(currentMode() == .hidden)

    // 3. Enter Edit mode while hidden: recovery pill appears inside drawer.
    isEditingFeeds = true
    #expect(currentMode() == .editModeRestorePill)

    // 4. Tap "Show Circles" recovery pill in Edit mode: tile restores immediately.
    showCirclesEntry = true
    #expect(currentMode() == .entry(.companionTile))

    // 5. Hide via Edit mode minus badge: immediately flips to recovery pill while editing.
    showCirclesEntry = false
    #expect(currentMode() == .editModeRestorePill)

    // 6. Finish editing: recovery pill disappears so normal drawer stays clean.
    isEditingFeeds = false
    #expect(currentMode() == .hidden)

    // 7. Restore via Settings toggle: returns to companion tile immediately.
    showCirclesEntry = true
    #expect(currentMode() == .entry(.companionTile))

    // 8. Switching to an account without Circles keeps entry hidden even with preference true.
    #expect(currentMode(circlesAvailable: false) == .hidden)
  }

  @Test("Companion tile dimensions align to 4pt grid and satisfy 44pt minimum hit target")
  func companionTileDimensions() {
    let width = FeedsDrawerCirclesPolicy.companionTileWidth
    #expect(width >= 76 && width <= 84)
    #expect(width >= ControlHeight.minHitTarget)
    #expect(width.truncatingRemainder(dividingBy: 4) == 0)
  }
}

// MARK: - iOS Simulator Presentation & Geometry Verification

#if os(iOS) && DEBUG
extension DesignConsistencySnapshotTests {
  @Test("Paired companion tile matches Default Feed height, expands when hidden, shows edit controls, and stacks under AX3")
  func rendersAllCirclesDrawerStatesCleanly() async throws {
    let environment = ProcessInfo.processInfo.environment
    let snapshotDir = environment["CATBIRD_CIRCLES_SNAPSHOT_DIR"]
      ?? environment["CATBIRD_VISUAL_OUT_DIR"]
    let drawerSize = CGSize(width: 375, height: 640)

    // 1. Paired side-by-side (Dark/Dim + Light)
    let pairedDark = try await renderScenario(
      name: "circles-paired-dark",
      displayMode: .entry(.companionTile),
      isEditingFeeds: false,
      colorScheme: .dark,
      dynamicTypeSize: .large,
      size: drawerSize,
      snapshotDir: snapshotDir
    )
    let pairedLight = try await renderScenario(
      name: "circles-paired-light",
      displayMode: .entry(.companionTile),
      isEditingFeeds: false,
      colorScheme: .light,
      dynamicTypeSize: .large,
      size: drawerSize,
      snapshotDir: snapshotDir
    )

    for result in [pairedDark, pairedLight] {
      let defaultRect = try #require(result.frames["defaultFeed"])
      let circlesRect = try #require(result.frames["circles"])
      let pinnedRect = try #require(result.frames["pinnedHeader"])

      #expect(abs(defaultRect.height - circlesRect.height) <= 1.0, "Default Feed and Circles tile must match heights")
      #expect(abs(defaultRect.minY - circlesRect.minY) <= 1.0, "Default Feed and Circles tile must align vertically")
      #expect(defaultRect.maxX < circlesRect.minX, "Circles companion tile must sit beside Default Feed")
      #expect(circlesRect.width >= 76 && circlesRect.width <= 84)
      #expect(circlesRect.height >= ControlHeight.minHitTarget)
      #expect(pinnedRect.minY > defaultRect.maxY, "Pinned section must appear cleanly below the hero row")
      #expect(result.containsOCR("Default Feed"))
      #expect(result.containsOCR("Timeline"))
      #expect(result.containsOCR("Circles"))
      #expect(result.containsOCR("Pinned"))
    }

    // 2. Edit mode — Circles visible (shows hide badge overlay)
    let editVisibleDark = try await renderScenario(
      name: "circles-edit-visible-dark",
      displayMode: .entry(.companionTile),
      isEditingFeeds: true,
      colorScheme: .dark,
      dynamicTypeSize: .large,
      size: drawerSize,
      snapshotDir: snapshotDir
    )
    let editVisibleLight = try await renderScenario(
      name: "circles-edit-visible-light",
      displayMode: .entry(.companionTile),
      isEditingFeeds: true,
      colorScheme: .light,
      dynamicTypeSize: .large,
      size: drawerSize,
      snapshotDir: snapshotDir
    )
    for result in [editVisibleDark, editVisibleLight] {
      let defaultRect = try #require(result.frames["defaultFeed"])
      let circlesRect = try #require(result.frames["circles"])
      let hideRect = try #require(result.frames["hideCircles"])
      #expect(abs(defaultRect.height - circlesRect.height) <= 1.0)
      #expect(hideRect.width >= ControlHeight.minHitTarget - 0.5)
      #expect(hideRect.height >= ControlHeight.minHitTarget - 0.5)
      #expect(abs(hideRect.midY - circlesRect.minY) <= Space.md, "Hide badge must sit near the tile's top edge")
      #expect(abs(hideRect.midX - circlesRect.maxX) <= Space.md, "Hide badge must sit near the tile's trailing edge")
      #expect(result.containsOCR("Circles"))
    }

    // 3. Edit mode — Circles hidden (shows compact "Show Circles" recovery pill)
    let editRestoreDark = try await renderScenario(
      name: "circles-edit-restore-dark",
      displayMode: .editModeRestorePill,
      isEditingFeeds: true,
      colorScheme: .dark,
      dynamicTypeSize: .large,
      size: drawerSize,
      snapshotDir: snapshotDir
    )
    let editRestoreLight = try await renderScenario(
      name: "circles-edit-restore-light",
      displayMode: .editModeRestorePill,
      isEditingFeeds: true,
      colorScheme: .light,
      dynamicTypeSize: .large,
      size: drawerSize,
      snapshotDir: snapshotDir
    )
    let pairedDefaultWidth = try #require(pairedDark.frames["defaultFeed"]?.width)
    for result in [editRestoreDark, editRestoreLight] {
      let defaultRect = try #require(result.frames["defaultFeed"])
      let restoreRect = try #require(result.frames["restoreCircles"])
      #expect(defaultRect.width > pairedDefaultWidth + 70, "Default Feed must expand full-width when Circles is hidden")
      #expect(result.frames["circles"] == nil)
      #expect(restoreRect.height >= ControlHeight.minHitTarget - 0.5)
      #expect(result.containsOCR("Show Circles"))
    }

    // 4. Hidden state — Normal mode (Default Feed expanded 100% width, zero Circles chrome)
    let hiddenDark = try await renderScenario(
      name: "circles-hidden-dark",
      displayMode: .hidden,
      isEditingFeeds: false,
      colorScheme: .dark,
      dynamicTypeSize: .large,
      size: drawerSize,
      snapshotDir: snapshotDir
    )
    let hiddenLight = try await renderScenario(
      name: "circles-hidden-light",
      displayMode: .hidden,
      isEditingFeeds: false,
      colorScheme: .light,
      dynamicTypeSize: .large,
      size: drawerSize,
      snapshotDir: snapshotDir
    )
    for result in [hiddenDark, hiddenLight] {
      let defaultRect = try #require(result.frames["defaultFeed"])
      #expect(defaultRect.width > pairedDefaultWidth + 70, "Default Feed must fill 100% width when Circles is hidden")
      #expect(result.frames["circles"] == nil)
      #expect(!result.containsOCR("Circles"))
      #expect(result.containsOCR("Timeline"))
      #expect(result.containsOCR("Pinned"))
    }

    // 5. Accessibility Dynamic Type (AX3) — stacked compact 44pt capsule fallback
    let axDark = try await renderScenario(
      name: "circles-ax3-stacked-dark",
      displayMode: .entry(.stackedCapsule),
      isEditingFeeds: false,
      colorScheme: .dark,
      dynamicTypeSize: .accessibility3,
      size: CGSize(width: 375, height: 760),
      snapshotDir: snapshotDir
    )
    let axLight = try await renderScenario(
      name: "circles-ax3-stacked-light",
      displayMode: .entry(.stackedCapsule),
      isEditingFeeds: false,
      colorScheme: .light,
      dynamicTypeSize: .accessibility3,
      size: CGSize(width: 375, height: 760),
      snapshotDir: snapshotDir
    )
    for result in [axDark, axLight] {
      let defaultRect = try #require(result.frames["defaultFeed"])
      let circlesRect = try #require(result.frames["circles"])
      #expect(circlesRect.minY >= defaultRect.maxY - 0.5, "Stacked AX3 Circles capsule must sit below Default Feed")
      #expect(circlesRect.height >= ControlHeight.minHitTarget)
      #expect(abs(circlesRect.width - defaultRect.width) <= 2.0, "Stacked capsule must match Default Feed width")
      #expect(result.containsOCR("Default Feed"))
      #expect(result.containsOCR("Timeline"))
      #expect(result.containsOCR("Circles"))
    }
  }

  private struct RenderResult {
    let frames: [String: CGRect]
    let ocrLines: [String]

    func containsOCR(_ needle: String) -> Bool {
      let normalizedNeedle = needle.lowercased()
      return ocrLines.joined(separator: " ").lowercased().contains(normalizedNeedle)
    }
  }

  private func renderScenario(
    name: String,
    displayMode: FeedsDrawerCirclesDisplayMode,
    isEditingFeeds: Bool,
    colorScheme: ColorScheme,
    dynamicTypeSize: DynamicTypeSize,
    size: CGSize,
    snapshotDir: String?
  ) async throws -> RenderResult {
    let recorder = FrameRecorder()
    let theme = CatbirdThemeColors(
      colorScheme: colorScheme,
      darkThemeMode: .dim,
      accentOption: .catbird,
      isHighContrast: false
    )
    let previousContentSizeCategory = FontManager.overrideContentSizeCategory
    FontManager.overrideContentSizeCategory = dynamicTypeSize.isAccessibilitySize ? .accessibilityExtraLarge : .large
    defer { FontManager.overrideContentSizeCategory = previousContentSizeCategory }
    let fixture = FeedsCirclesVisualFixture(
      displayMode: displayMode,
      isEditingFeeds: isEditingFeeds,
      theme: theme
    )
    .environment(\.catbirdTheme, theme)
    .environment(\.colorScheme, colorScheme)
    .environment(\.dynamicTypeSize, dynamicTypeSize)
    .environment(\.inSideDrawer, true)
    .environment(\.layoutDirection, .leftToRight)
    .environment(\.fontManager, FontManager())
    .environment(\.feedsDrawerFrameObserver) { id, frame in
      recorder.frames[id] = frame
    }

    let controller = UIHostingController(rootView: fixture)
    controller.safeAreaRegions = []
    controller.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light
    controller.view.frame = CGRect(origin: .zero, size: size)
    controller.view.backgroundColor = UIColor(theme.surface(.canvas))

    let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    let window = scene.map { UIWindow(windowScene: $0) } ?? UIWindow(frame: CGRect(origin: .zero, size: size))
    window.frame = CGRect(origin: .zero, size: size)
    window.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light
    window.rootViewController = controller
    window.isHidden = false
    window.makeKeyAndVisible()
    defer {
      window.isHidden = true
      window.rootViewController = nil
    }

    var expectedFrames = ["defaultFeed", "pinnedHeader"]
    switch displayMode {
    case .entry:
      expectedFrames.append("circles")
      if isEditingFeeds { expectedFrames.append("hideCircles") }
    case .editModeRestorePill:
      expectedFrames.append("restoreCircles")
    case .hidden:
      break
    }

    var image = UIImage()
    var didDraw = false
    for _ in 0..<8 {
      try await Task.sleep(for: .milliseconds(75))
      window.layoutIfNeeded()
      controller.view.layoutIfNeeded()
      let format = UIGraphicsImageRendererFormat()
      format.scale = 3
      format.opaque = true
      image = UIGraphicsImageRenderer(bounds: controller.view.bounds, format: format).image { ctx in
        controller.view.backgroundColor?.setFill()
        ctx.fill(controller.view.bounds)
        didDraw = controller.view.drawHierarchy(in: controller.view.bounds, afterScreenUpdates: true)
      }
      if didDraw && expectedFrames.allSatisfy({ recorder.frames[$0] != nil }) {
        break
      }
    }

    #expect(didDraw, "UIKit must render \(name)")
    let png = try #require(image.pngData())
    Attachment.record(Array(png), named: "\(name).png")
    if let snapshotDir, !snapshotDir.isEmpty {
      let dirURL = URL(fileURLWithPath: snapshotDir, isDirectory: true)
      try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
      try png.write(to: dirURL.appendingPathComponent("\(name).png"))
    }

    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.recognitionLanguages = ["en-US"]
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(cgImage: try #require(image.cgImage), options: [:]).perform([request])
    let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }

    return RenderResult(frames: recorder.frames, ocrLines: lines)
  }
}

@MainActor
private final class FrameRecorder {
  var frames: [String: CGRect] = [:]
}

private struct FeedsCirclesVisualFixture: View {
  let displayMode: FeedsDrawerCirclesDisplayMode
  let isEditingFeeds: Bool
  let theme: CatbirdThemeColors
  @Namespace private var defaultFeedGlassNamespace

  private var matchesCompanionHeight: Bool {
    displayMode == .entry(.companionTile)
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: Space.md) {
        FeedsAccountIdentity(displayName: "Josh", handle: "josh.uno", avatarSize: AvatarSize.lg) {
          Circle()
            .fill(theme.accentChrome)
            .overlay {
              Text("J")
                .appFont(AppTextRole.headline)
                .foregroundStyle(theme.onAccent)
            }
        }
        .padding(.top, Space.md)

        HStack(spacing: Space.md) {
          Text("Feeds")
            .appFont(AppTextRole.title1.weight(.bold))
            .foregroundStyle(theme.text(.primary))
            .frame(maxWidth: .infinity, alignment: .leading)
          HStack(spacing: Space.md) {
            headerCircle("plus")
            headerCircle("list.bullet")
            headerCircle(isEditingFeeds ? "checkmark" : "pencil")
          }
        }

        FeedsDefaultAndCirclesRow(
          displayMode: displayMode,
          isEditingFeeds: isEditingFeeds,
          isCirclesEnabled: true,
          isEnablingCircles: false,
          onOpenCircles: {},
          onHideCircles: {},
          onRestoreCircles: {}
        ) {
          defaultFeedFixtureCard
        }

        HStack(spacing: Space.sm) {
          Image(systemName: "pin.fill")
            .accessibilityHidden(true)
          Text("Pinned")
          Spacer()
        }
        .appFont(AppTextRole.headline)
        .foregroundStyle(theme.text(.secondary))
        .padding(.top, Space.sm)
        .reportFeedsDrawerFrame("pinnedHeader")

        LazyVGrid(
          columns: Array(repeating: GridItem(.flexible(), spacing: Space.md), count: 4),
          spacing: Space.md
        ) {
          sampleFeedTile("fu", symbol: "sparkles", tint: theme.semantic(.warning))
          sampleFeedTile("Catbird Discover", symbol: "bird.fill", tint: theme.accentChrome)
          sampleFeedTile("For You", symbol: "heart.fill", tint: theme.semantic(.danger))
          sampleFeedTile("Discover", symbol: "flame.fill", tint: theme.semantic(.info))
        }
      }
      .padding(.horizontal, Space.lg)
      .padding(.bottom, Space.xl)
    }
    .coordinateSpace(name: FeedsDrawerLayoutProbe.coordinateSpace)
  }

  private var defaultFeedFixtureCard: some View {
    FeedsDefaultFeedLabel(name: "Timeline", isSelected: true) {
      ZStack {
        BrandGradientFill()
        Image(systemName: "clock")
          .catbirdSymbol(.toolbar, weight: .medium)
          .foregroundStyle(theme.onAccent)
      }
      .frame(width: AvatarSize.lg, height: AvatarSize.lg)
      .catbirdClip(.md)
    }
    .padding(Space.md)
    .frame(maxWidth: .infinity, maxHeight: matchesCompanionHeight ? .infinity : nil)
    .modifier(
      LaunchpadSelectionGlass(
        isSelected: true,
        isDropTarget: false,
        cornerRadius: Radius.xl.value,
        namespace: defaultFeedGlassNamespace,
        isEnabled: true
      )
    )
    .contentShape(Radius.xl.shape)
    .reportFeedsDrawerFrame("defaultFeed")
  }

  private func headerCircle(_ symbol: String) -> some View {
    Image(systemName: symbol)
      .catbirdSymbol(.compact, weight: .semibold)
      .foregroundStyle(theme.accentChrome)
      .frame(width: ControlHeight.minHitTarget, height: ControlHeight.minHitTarget)
      .catbirdGlass(.regular, in: Circle(), interactive: true)
  }

  private func sampleFeedTile(_ title: String, symbol: String, tint: Color) -> some View {
    FeedsGridFeedLabel(title: title, isSelected: false, iconSize: 64, itemWidth: 76) {
      ZStack {
        tint
        Image(systemName: symbol)
          .catbirdSymbol(.toolbar, weight: .medium)
          .foregroundStyle(theme.onAccent)
      }
    }
    .modifier(
      FeedRemovalBadgeOverlay(
        isEditing: isEditingFeeds,
        iconSize: 64,
        iconTopInset: 6,
        action: {}
      )
    )
  }

}
#endif
