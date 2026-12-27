//
//  DesignConsistencySnapshotTests.swift
//  CatbirdTests
//
//  Tier-1 deterministic visual snapshot & runtime design-inspector suite.
//  Runs in-process across all 6 Orthogonal Trap Profiles (`CatbirdTrapProfile.allCases`)
//  against Kit primitives and mocked offline production surfaces (`CatbirdCatalogSurface`),
//  exporting `<surface>__<profile>.{png,json}` receipts when `CATBIRD_VISUAL_OUT_DIR` is set.
//

#if os(iOS) && DEBUG
import CoreGraphics
import CoreText
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import Catbird

@Suite("Design consistency visual & runtime audit", .serialized)
@MainActor
struct DesignConsistencySnapshotTests {

  // MARK: - 1. Kit Gallery Across All 6 Orthogonal Trap Profiles

  @Test("Kit Gallery renders cleanly across all 6 orthogonal trap profiles")
  func kitGalleryAcrossAllSixTrapProfiles() async throws {
    let initialConfig = CatbirdCatalogLaunchConfig(
      surface: .kit,
      profile: .baselineLight,
      inspectorEnabled: false,
      disableAnimations: true,
      hideChrome: true
    )
    let session = try await CatbirdCatalogEnvironment.makeSession(for: initialConfig, strictOffline: true)
    defer {
      FontManager.overrideContentSizeCategory = nil
      session.cleanup()
    }

    for profile in selectedProfiles() {
      let result = try await renderAndAudit(
        surface: .kit,
        profile: profile,
        session: session
      )

      #expect(!result.pngData.isEmpty, "kit__\(profile.rawValue) produced empty PNG")
      #expect(result.imageSize.width > 0 && result.imageSize.height > 0)

      // Kit primitives must uphold core runtime invariants across every trap profile.
      let report = result.auditReport
      #expect(
        report.counts.hitTarget == 0,
        "kit__\(profile.rawValue) has <44pt hit targets: \(describe(report.violations, category: .hitTarget))"
      )
      #expect(
        report.counts.accentLeak == 0,
        "kit__\(profile.rawValue) leaked hardcoded blue: \(describe(report.violations, category: .accentLeak))"
      )
      #expect(
        report.counts.reduceTransparency == 0,
        "kit__\(profile.rawValue) leaked translucent glass under Reduce Transparency: \(describe(report.violations, category: .reduceTransparency))"
      )

      verifyBaselineIfPresent(result)
    }
  }

  // MARK: - 2. Full Offline Catalog Surface × Trap Profile Matrix

    private static let offlineCatalogSurfaces: [CatbirdCatalogSurface] =
      CatbirdCatalogSurface.allCases.filter { $0 != .kit }

    @Test(
      "Offline catalog surfaces render & emit visual QA receipts across trap profiles",
      arguments: offlineCatalogSurfaces
    )
    func offlineCatalogSurfacesMatrix(surface: CatbirdCatalogSurface) async throws {
      guard selectedSurfaces().contains(surface) else { return }

    let initialConfig = CatbirdCatalogLaunchConfig(
        surface: surface,
      profile: .baselineLight,
      inspectorEnabled: false,
      disableAnimations: true,
      hideChrome: true
    )
    let session = try await CatbirdCatalogEnvironment.makeSession(for: initialConfig, strictOffline: true)
    defer {
      FontManager.overrideContentSizeCategory = nil
      session.cleanup()
    }

    let strictAudit = ProcessInfo.processInfo.environment["CATBIRD_STRICT_DESIGN_AUDIT"] == "1"
    var strictFailures: [String] = []

      for profile in selectedProfiles() {
        let result = try await renderAndAudit(
          surface: surface,
          profile: profile,
          session: session
        )
        let stem = "\(surface.rawValue)__\(profile.rawValue)"
        #expect(!result.pngData.isEmpty, "\(stem) produced empty PNG")
        #expect(result.imageSize.width > 0 && result.imageSize.height > 0)

        verifyBaselineIfPresent(result)

        if surface == .composer || surface == .storyEditor {
          let report = result.auditReport
          #expect(
            report.counts.hitTarget == 0,
            "\(stem) has undersized controls: \(describe(report.violations, category: .hitTarget))"
          )
        }
        if strictAudit && result.auditReport.counts.total > 0 {
          strictFailures.append("\(stem): \(result.auditReport.counts.total) violation(s)")
        }
      }

    if strictAudit {
      #expect(
        strictFailures.isEmpty,
        "Strict design audit violations: \(strictFailures.joined(separator: "; "))"
      )
    }
  }

  // MARK: - 3. Synthetic Detector Proofs (Verifies Every Inspector Check Fires & Clears)

  @Test("Hit-target detector flags 32x32 UIButton and passes 44x44 UIButton")
  func hitTargetDetectorFlagsUndersizedButtonAndPasses44ptControl() {
    let container = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
    let smallButton = UIButton(frame: CGRect(x: 16, y: 16, width: 32, height: 32))
    smallButton.accessibilityIdentifier = "fixture.smallButton"
    smallButton.setTitle("X", for: .normal)
    container.addSubview(smallButton)

    let validButton = UIButton(frame: CGRect(x: 16, y: 80, width: 44, height: 44))
    validButton.accessibilityIdentifier = "fixture.validButton"
    validButton.setTitle("OK", for: .normal)
    container.addSubview(validButton)

    let report = CatbirdDesignInspector.audit(
      rootView: container,
      context: CatbirdDesignAuditContext(surface: "synthetic-hit", profile: "baseline-light")
    )

    #expect(report.counts.hitTarget == 1)
    #expect(report.violations.first?.identifier == "fixture.smallButton")
  }

  @Test("Font-bypass detector flags system font and passes monospaced font under oled-font-trap")
  func fontBypassDetectorFlagsNonMonospacedLabelUnderOledFontTrap() {
    let container = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
    container.backgroundColor = .black

    let bypassedLabel = UILabel(frame: CGRect(x: 16, y: 16, width: 280, height: 24))
    bypassedLabel.text = "Hardcoded raw system font"
    bypassedLabel.font = UIFont.systemFont(ofSize: 16)
    bypassedLabel.textColor = .white
    bypassedLabel.accessibilityIdentifier = "fixture.rawFontLabel"
    container.addSubview(bypassedLabel)

    let compliantLabel = UILabel(frame: CGRect(x: 16, y: 56, width: 280, height: 24))
    compliantLabel.text = "FontManager monospaced text"
    compliantLabel.font = UIFont.monospacedSystemFont(ofSize: 16, weight: UIFont.Weight.regular)
    compliantLabel.textColor = .white
    compliantLabel.accessibilityIdentifier = "fixture.monoLabel"
    container.addSubview(compliantLabel)

    let report = CatbirdDesignInspector.audit(
      rootView: container,
      context: CatbirdDesignAuditContext(
        surface: "synthetic-font",
        profile: "oled-font-trap",
        theme: "black",
        accent: "lavender",
        fontStyle: "monospaced"
      )
    )

    #expect(report.counts.nonAppFont == 1)
    #expect(report.violations.first { $0.category == .nonAppFont }?.identifier == "fixture.rawFontLabel")
  }

  @Test("Accent-leak detector flags hardcoded blue under sunrise accent and masks out user photos")
  func accentLeakDetectorFlagsHardcodedBlueViewAndPixelsAndIgnoresPhotos() throws {
    let container = UIView(frame: CGRect(x: 0, y: 0, width: 200, height: 200))
    container.backgroundColor = UIColor(red: 0.11, green: 0.12, blue: 0.15, alpha: 1.0)

    let leakedView = UIView(frame: CGRect(x: 16, y: 16, width: 64, height: 48))
    leakedView.backgroundColor = UIColor(red: 0.0, green: 0.48, blue: 1.0, alpha: 1.0)
    leakedView.accessibilityIdentifier = "fixture.hardcodedBlue"
    container.addSubview(leakedView)

    let compliantView = UIView(frame: CGRect(x: 96, y: 16, width: 64, height: 48))
    compliantView.backgroundColor = UIColor(red: 1.0, green: 0.58, blue: 0.37, alpha: 1.0)
    compliantView.accessibilityIdentifier = "fixture.sunriseAccent"
    container.addSubview(compliantView)

    let renderer = UIGraphicsImageRenderer(size: container.bounds.size)
    let raster = renderer.image { ctx in
      container.layer.render(in: ctx.cgContext)
    }
    let cgImage = try #require(raster.cgImage)

    let report = CatbirdDesignInspector.audit(
      rootView: container,
      context: CatbirdDesignAuditContext(
        surface: "synthetic-accent",
        profile: "dim-accent-trap",
        theme: "dim",
        accent: "sunrise"
      ),
      renderedImage: cgImage
    )

    #expect(report.counts.accentLeak >= 1)
    #expect(report.metrics.blueLeakPixelRatio > CatbirdDesignInspector.bluePixelLeakThreshold)
    #expect(report.violations.contains { $0.identifier == "fixture.hardcodedBlue" })
    #expect(!report.violations.contains { $0.identifier == "fixture.sunriseAccent" })
  }

  @Test("Corner-radius and off-4pt-grid detectors flag raw drift and pass CatbirdTokens")
  func cornerRadiusAndOffGridSpacingDetectorsFlagDriftAndPassCatbirdTokens() {
    let container = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
    container.backgroundColor = .white

    let badCard = UIView(frame: CGRect(x: 16, y: 16, width: 120, height: 60))
    badCard.backgroundColor = .lightGray
    badCard.layer.cornerRadius = 10
    badCard.layer.cornerCurve = .circular
    badCard.layer.masksToBounds = true
    badCard.accessibilityIdentifier = "fixture.badRadiusCard"
    container.addSubview(badCard)

    let goodCard = UIView(frame: CGRect(x: 152, y: 16, width: 120, height: 60))
    goodCard.backgroundColor = .lightGray
    goodCard.layer.cornerRadius = Radius.md.value
    goodCard.layer.cornerCurve = .continuous
    goodCard.layer.masksToBounds = true
    goodCard.accessibilityIdentifier = "fixture.goodRadiusCard"
    container.addSubview(goodCard)

    let badStack = UIStackView(arrangedSubviews: [UIView(), UIView()])
    badStack.frame = CGRect(x: 16, y: 96, width: 200, height: 48)
    badStack.spacing = 6
    badStack.accessibilityIdentifier = "fixture.offGridStack"
    container.addSubview(badStack)

    let goodStack = UIStackView(arrangedSubviews: [UIView(), UIView()])
    goodStack.frame = CGRect(x: 16, y: 160, width: 200, height: 48)
    goodStack.spacing = Space.sm
    goodStack.accessibilityIdentifier = "fixture.onGridStack"
    container.addSubview(goodStack)

    let report = CatbirdDesignInspector.audit(
      rootView: container,
      context: CatbirdDesignAuditContext(surface: "synthetic-geometry", profile: "baseline-light")
    )

    #expect(report.counts.cornerRadius == 1)
    #expect(report.violations.contains { $0.category == .cornerRadius && $0.identifier == "fixture.badRadiusCard" })
    #expect(report.counts.offGridSpacing == 1)
    #expect(report.violations.contains { $0.category == .offGridSpacing && $0.identifier == "fixture.offGridStack" })
  }

  @Test("Reduce-transparency and contrast detectors flag unguarded glass and low-contrast labels")
  func reduceTransparencyAndSurfaceContrastDetectorsFlagFailuresAndPassCompliantViews() {
    let container = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 240))
    container.backgroundColor = .white

    let unguardedBlur = UIVisualEffectView(effect: UIBlurEffect(style: .systemThinMaterial))
    unguardedBlur.frame = CGRect(x: 16, y: 16, width: 200, height: 48)
    unguardedBlur.accessibilityIdentifier = "fixture.unguardedBlur"
    container.addSubview(unguardedBlur)

    let lowContrastLabel = UILabel(frame: CGRect(x: 16, y: 80, width: 240, height: 24))
    lowContrastLabel.text = "Low contrast caption"
    lowContrastLabel.textColor = UIColor(white: 0.85, alpha: 1.0)
    lowContrastLabel.font = UIFont.systemFont(ofSize: 14)
    lowContrastLabel.accessibilityIdentifier = "fixture.lowContrast"
    container.addSubview(lowContrastLabel)

    let highContrastLabel = UILabel(frame: CGRect(x: 16, y: 120, width: 240, height: 24))
    highContrastLabel.text = "Readable body text"
    highContrastLabel.textColor = .black
    highContrastLabel.font = UIFont.systemFont(ofSize: 16)
    highContrastLabel.accessibilityIdentifier = "fixture.highContrast"
    container.addSubview(highContrastLabel)

    let report = CatbirdDesignInspector.audit(
      rootView: container,
      context: CatbirdDesignAuditContext(
        surface: "synthetic-glass-contrast",
        profile: "glass-reduce-transparency",
        theme: "light",
        reduceTransparency: true
      )
    )

    #expect(report.counts.reduceTransparency == 1)
    #expect(report.violations.contains { $0.identifier == "fixture.unguardedBlur" })
    #expect(report.counts.surfaceContrast == 1)
    #expect(report.violations.contains { $0.identifier == "fixture.lowContrast" })
    #expect(!report.violations.contains { $0.identifier == "fixture.highContrast" })
  }

  @Test("Snapshot oracle computes SSIM 1.0 for identical images, flags visual diffs, and round-trips report JSON")
  func snapshotOracleDetectsVisualDiffAndRoundTripsAuditReportJSON() throws {
    let size = CGSize(width: 128, height: 128)
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1

    let baseImg = try #require(
      UIGraphicsImageRenderer(size: size, format: format).image { ctx in
        UIColor.white.setFill()
        ctx.fill(CGRect(origin: .zero, size: size))
        UIColor.darkGray.setFill()
        ctx.fill(CGRect(x: 16, y: 16, width: 96, height: 32))
      }.cgImage
    )

    let identical = try CatbirdSnapshotOracle.compareImages(
      baseline: baseImg,
      candidate: baseImg,
      stem: "oracle-identical"
    )
    #expect(identical.matched)
    #expect(identical.ssim == 1.0)
    #expect(identical.pixelDeltaRatio == 0.0)

    let alteredImg = try #require(
      UIGraphicsImageRenderer(size: size, format: format).image { ctx in
        UIColor.white.setFill()
        ctx.fill(CGRect(origin: .zero, size: size))
        UIColor.systemRed.setFill()
        ctx.fill(CGRect(x: 16, y: 16, width: 96, height: 64))
      }.cgImage
    )

    let tempDiffDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("catbird-oracle-diff-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDiffDir) }

    let diffed = try CatbirdSnapshotOracle.compareImages(
      baseline: baseImg,
      candidate: alteredImg,
      stem: "oracle-altered",
      diffOutputDirectory: tempDiffDir
    )
    #expect(!diffed.matched)
    #expect(diffed.pixelDeltaRatio > 0.1)
    #expect(diffed.ssim < 0.98)
    let diffURL = try #require(diffed.diffImageURL)
    #expect(FileManager.default.fileExists(atPath: diffURL.path))

    // Verify JSON receipt schema round-trips cleanly.
    let report = CatbirdDesignAuditReport.make(
      surface: "kit",
      profile: "baseline-light",
      viewport: CatbirdDesignAuditReport.Viewport(width: 402, height: 874, scale: 2),
      theme: "light",
      accent: "default",
      fontStyle: "system",
      dynamicType: "L",
      reduceTransparency: false,
      reduceMotion: false,
      highContrast: false,
      violations: []
    )
    let encoded = try report.jsonData(prettyPrinted: true)
    let decoded = try JSONDecoder().decode(CatbirdDesignAuditReport.self, from: encoded)
    #expect(decoded == report)
    #expect(decoded.schemaVersion == 1)
    #expect(decoded.counts.total == 0)
  }

  // MARK: - 4. Anti-Regression Guards (White-on-Blue, Profile Action Row, Widened Nav Title)

  @Test("FAB and Primary button render crisp white foreground ink on Catbird blue in Light and Dim")
  func fabAndPrimaryButtonRenderWhiteInkOnCatbirdBlueInLightAndDim() async throws {
    let modes: [(label: String, scheme: ColorScheme, uiStyle: UIUserInterfaceStyle)] = [
      ("baseline-light", .light, .light),
      ("dim", .dark, .dark),
    ]

    for mode in modes {
      let theme = CatbirdThemeColors.resolve(
        colorScheme: mode.scheme,
        darkThemeMode: .dim,
        accent: .catbird,
        isHighContrast: false
      )
      let highContrastTheme = CatbirdThemeColors.resolve(
        colorScheme: mode.scheme,
        darkThemeMode: .dim,
        accent: .catbird,
        isHighContrast: true
      )

      // Token-level white-on-blue invariant (prevents #0B0D12 black-on-blue regression).
      #expect(
        theme.onAccentSRGB.red >= 0.95 && theme.onAccentSRGB.green >= 0.95 && theme.onAccentSRGB.blue >= 0.95,
        "\(mode.label): Catbird blue onAccentSRGB must be pure white, got \(theme.onAccentSRGB.hexString)"
      )
      #expect(
        highContrastTheme.onAccentSRGB.red >= 0.95 && highContrastTheme.onAccentSRGB.green >= 0.95 && highContrastTheme.onAccentSRGB.blue >= 0.95,
        "\(mode.label) high-contrast: Catbird blue onAccentSRGB must stay pure white, got \(highContrastTheme.onAccentSRGB.hexString)"
      )

      // 1. Primary Button rendered on neutral mid-gray backdrop so neither white nor black ink blends with backdrop.
      let neutralBackdrop = Color(.sRGB, red: 0.5, green: 0.5, blue: 0.5, opacity: 1.0)
      let primaryButtonView = ZStack {
        neutralBackdrop.ignoresSafeArea()
        Button("Post") {}
          .buttonStyle(.catbird(.primary, size: .md))
      }
      .environment(\.catbirdTheme, theme)
      .environment(\.colorScheme, mode.scheme)
      .tint(theme.accentChrome)

      let primaryCapture = try await renderIsolatedView(
        primaryButtonView,
        viewportSize: CGSize(width: 240, height: 120),
        userInterfaceStyle: mode.uiStyle,
        surface: "regression-primary-button",
        profile: mode.label
      )
      try assertWhiteInkOnBlueChrome(
        cgImage: primaryCapture.cgImage,
        context: "Primary button (\(mode.label))",
        insetFraction: 0.08
      )

      // 2. Compose FAB rendered on neutral mid-gray backdrop.
      let fabView = ZStack {
        neutralBackdrop.ignoresSafeArea()
        FAB(
          composeAction: {},
          feedsAction: {},
          showFeedsButton: false,
          hasMinimizedComposer: false,
          newPostAction: {},
          showDraftsAction: {},
          takePhotoAction: {},
          recordVideoAction: {}
        )
      }
      .environment(\.catbirdTheme, theme)
      .environment(\.colorScheme, mode.scheme)
      .tint(theme.accentChrome)

      let fabCapture = try await renderIsolatedView(
        fabView,
        viewportSize: CGSize(width: 180, height: 180),
        userInterfaceStyle: mode.uiStyle,
        surface: "regression-compose-fab",
        profile: mode.label
      )
      try assertWhiteInkOnBlueChrome(
        cgImage: fabCapture.cgImage,
        context: "Compose FAB (\(mode.label))",
        insetFraction: 0.16
      )
    }
  }

  @Test("Profile action row controls share 40pt visual height and >=44pt hit area in Following and Follow states")
  func profileActionRowControlsShare40ptHeightAnd44ptHitArea() async throws {
    let previousCategory = FontManager.overrideContentSizeCategory
    FontManager.overrideContentSizeCategory = .large
    defer { FontManager.overrideContentSizeCategory = previousCategory }

    let theme = CatbirdThemeColors.resolve(
      colorScheme: .light,
      darkThemeMode: .dim,
      accent: .catbird,
      isHighContrast: false
    )
    let scale: CGFloat = 2.0

    for state in [FollowButtonState.following, FollowButtonState.notFollowing] {
      let stateLabel = state == .following ? "following" : "follow"
      let rowView = ZStack {
        theme.surface(.canvas).ignoresSafeArea()
        HStack(spacing: Space.sm) {
          CatbirdIconButton(
            systemImage: "message",
            label: "Message",
            size: .md,
            style: .muted
          ) {}
          .accessibilityIdentifier("profile.action.message")

          FollowButton(state: state, size: .regular) {}
            .accessibilityIdentifier("profile.action.follow")

          Menu {
            Button("Posts") {}
          } label: {
            CatbirdIconCircleLabel(
              systemImage: "bell",
              size: .md,
              style: .muted
            )
          }
          .accessibilityIdentifier("profile.action.bell")
        }
        .padding(Space.lg)
      }
      .environment(\.catbirdTheme, theme)
      .environment(\.colorScheme, .light)
      .environment(\.dynamicTypeSize, .large)
      .tint(theme.accentChrome)

      let capture = try await renderIsolatedView(
        rowView,
        viewportSize: CGSize(width: 340, height: 120),
        scale: scale,
        userInterfaceStyle: .light,
        surface: "regression-profile-row-\(stateLabel)",
        profile: "baseline-light"
      )

      #expect(
        capture.auditReport.counts.hitTarget == 0,
        "Profile row (\(stateLabel)) reported hit-target violation: \(describe(capture.auditReport.violations, category: .hitTarget))"
      )

      // Locate all 3 interactive controls ([ message ] [ follow/following ] [ bell ]).
      let targetIDs = ["profile.action.message", "profile.action.follow", "profile.action.bell"]
      var controls: [CatbirdInspectorAccessibilityElement] = targetIDs.compactMap { id in
        capture.axElements.first { $0.identifier == id }
      }
      if controls.count != 3 {
        controls = capture.axElements
          .filter { $0.isInteractive && $0.frame.width > 1 && $0.frame.height > 1 }
          .sorted { $0.frame.minX < $1.frame.minX }
      }
      #expect(
        controls.count == 3,
        "Profile row (\(stateLabel)) expected 3 interactive controls, found \(controls.count)"
      )
      guard controls.count == 3 else { continue }

      // 1. Assert >=44pt interactive hit area on every control.
      for (index, control) in controls.enumerated() {
        #expect(
          control.frame.width >= 43.5 && control.frame.height >= 43.5,
          "Profile row (\(stateLabel)) control #\(index) (\(control.identifier ?? control.label ?? "unknown")) hit frame \(control.frame.size) is below 44pt minimum"
        )
      }

      // 2. Measure rendered visual chrome height in points from RGBA raster (must be 40pt ± 0.5pt & identical).
      let visualHeights = try measureControlVisualHeights(
        cgImage: capture.cgImage,
        controlFramesInPoints: controls.map(\.frame),
        scale: scale
      )
      for (index, heightPt) in visualHeights.enumerated() {
        #expect(
          abs(heightPt - ControlHeight.md) <= 0.5,
          "Profile row (\(stateLabel)) control #\(index) visual height \(String(format: "%.2f", heightPt))pt expected \(ControlHeight.md)pt ± 0.5pt"
        )
      }
      if let minH = visualHeights.min(), let maxH = visualHeights.max() {
        #expect(
          (maxH - minH) <= 0.5,
          "Profile row (\(stateLabel)) control heights diverge: \(visualHeights.map { String(format: "%.2f", $0) }.joined(separator: ", "))pt"
        )
      }
    }
  }

  @Test("Navigation inline title font carries widened width trait (wdth > 100)")
  func navigationInlineTitleFontCarriesWidenedWidthTrait() throws {
    NavigationFontConfig.invalidateCache()
    defer { NavigationFontConfig.invalidateCache() }

    let fontManager = FontManager()
    fontManager.fontStyle = "system"
    fontManager.fontSize = "default"
    fontManager.dynamicTypeEnabled = true

    let inlineTitleFont = NavigationFontConfig.createTitleFont(fontManager: fontManager)
    let inlineWdth = try #require(
      extractOpenTypeWidthAxis(from: inlineTitleFont),
      "NavigationFontConfig.createTitleFont must carry an explicit OpenType 'wdth' variation axis"
    )
    #expect(
      inlineWdth > 100.0,
      "Inline navigation title font must be widened (wdth > 100), got wdth=\(inlineWdth)"
    )

    let largeTitleFont = NavigationFontConfig.createLargeTitleFont(fontManager: fontManager)
    let largeWdth = try #require(
      extractOpenTypeWidthAxis(from: largeTitleFont),
      "NavigationFontConfig.createLargeTitleFont must carry an explicit OpenType 'wdth' variation axis"
    )
    #expect(
      largeWdth > 100.0,
      "Large navigation title font must be widened (wdth > 100), got wdth=\(largeWdth)"
    )
  }

  // MARK: - Helpers

  private struct IsolatedRenderResult {
    let cgImage: CGImage
    let axElements: [CatbirdInspectorAccessibilityElement]
    let auditReport: CatbirdDesignAuditReport
  }

  /// Renders a SwiftUI view inside an isolated fixed-viewport `UIWindow` without emitting
  /// files into `CATBIRD_VISUAL_OUT_DIR` or comparing against Screen Wall golden baselines.
  private func renderIsolatedView<V: View>(
    _ view: V,
    viewportSize: CGSize,
    scale: CGFloat = 2.0,
    userInterfaceStyle: UIUserInterfaceStyle,
    surface: String,
    profile: String
  ) async throws -> IsolatedRenderResult {
    let scene = try #require(
      UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).first,
      "No active UIWindowScene in test host"
    )

    let releaseAX = AppAccessibility.enable()
    defer { releaseAX() }

    let previousKeyWindow = scene.windows.first(where: \.isKeyWindow)
    let animationsWereEnabled = UIView.areAnimationsEnabled
    UIView.setAnimationsEnabled(false)
    defer { UIView.setAnimationsEnabled(animationsWereEnabled) }

    let host = UIHostingController(rootView: view)
    host.overrideUserInterfaceStyle = userInterfaceStyle
    host.traitOverrides.preferredContentSizeCategory = .large

    let window = UIWindow(windowScene: scene)
    window.frame = CGRect(origin: .zero, size: viewportSize)
    window.overrideUserInterfaceStyle = userInterfaceStyle
    window.backgroundColor = .systemBackground
    window.rootViewController = host
    window.makeKeyAndVisible()
    defer {
      window.endEditing(true)
      window.isHidden = true
      window.rootViewController = nil
        window.windowScene = nil
      previousKeyWindow?.makeKey()
    }

    for _ in 0..<6 {
      host.view.frame = CGRect(origin: .zero, size: viewportSize)
      host.view.setNeedsLayout()
      host.view.layoutIfNeeded()
      try? await Task.sleep(for: .milliseconds(25))
    }

    let targetView = try #require(host.view)
    let format = UIGraphicsImageRendererFormat()
    format.scale = scale
    format.opaque = true
    var rendered = false
    let image = UIGraphicsImageRenderer(bounds: targetView.bounds, format: format).image { _ in
      rendered = targetView.drawHierarchy(in: targetView.bounds, afterScreenUpdates: true)
    }
    #expect(rendered, "drawHierarchy returned false for \(surface)__\(profile)")
    let cgImage = try #require(image.cgImage)

    let axElements = AppAccessibility.elements(in: targetView).map { elem in
      let interactive = elem.traits.contains(.button)
        || elem.traits.contains(.link)
        || elem.traits.contains(.adjustable)
        || elem.traits.contains(.searchField)
      return CatbirdInspectorAccessibilityElement(
        identifier: elem.identifier,
        label: elem.label,
        isInteractive: interactive,
        frame: elem.frame
      )
    }

    let report = CatbirdDesignInspector.audit(
      rootView: targetView,
      context: CatbirdDesignAuditContext(
        surface: surface,
        profile: profile,
        theme: userInterfaceStyle == .dark ? "dim" : "light",
        accent: "catbird"
      ),
      renderedImage: cgImage,
      accessibilityElements: axElements
    )

    return IsolatedRenderResult(cgImage: cgImage, axElements: axElements, auditReport: report)
  }

  private func extractSRGBPixels(from image: CGImage) throws -> [UInt8] {
    let width = image.width
    let height = image.height
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(
      CGContext(
        data: &bytes,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
      )
    )
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return bytes
  }

  /// Verifies that a Catbird-blue control renders bright white ink inside its blue chrome
  /// with zero dark/black `#0B0D12` ink pixels.
  private func assertWhiteInkOnBlueChrome(
    cgImage: CGImage,
    context: String,
    insetFraction: Double
  ) throws {
    let width = cgImage.width
    let height = cgImage.height
    let rgba = try extractSRGBPixels(from: cgImage)

    var minX = width
    var maxX = -1
    var minY = height
    var maxY = -1
    var bluePixels = 0

    for y in 0..<height {
      let rowOffset = y * width * 4
      for x in 0..<width {
        let off = rowOffset + x * 4
        let r = Int(rgba[off])
        let g = Int(rgba[off + 1])
        let b = Int(rgba[off + 2])
        if b >= 140 && (b - r) >= 22 && (b - g) >= 8 {
          bluePixels += 1
          if x < minX { minX = x }
          if x > maxX { maxX = x }
          if y < minY { minY = y }
          if y > maxY { maxY = y }
        }
      }
    }

    #expect(bluePixels > 200, "\(context): expected Catbird blue chrome pixels, found only \(bluePixels)")
    guard maxX > minX, maxY > minY else { return }

    let insetX = max(2, Int(Double(maxX - minX) * insetFraction))
    let insetY = max(2, Int(Double(maxY - minY) * insetFraction))
    let innerMinX = min(maxX, minX + insetX)
    let innerMaxX = max(innerMinX, maxX - insetX)
    let innerMinY = min(maxY, minY + insetY)
    let innerMaxY = max(innerMinY, maxY - insetY)

    var brightWhitePixels = 0
    var darkInkPixels = 0

    for y in innerMinY...innerMaxY {
      let rowOffset = y * width * 4
      for x in innerMinX...innerMaxX {
        let off = rowOffset + x * 4
        let r = Int(rgba[off])
        let g = Int(rgba[off + 1])
        let b = Int(rgba[off + 2])
        if r >= 200 && g >= 200 && b >= 200 {
          brightWhitePixels += 1
        } else if r <= 55 && g <= 55 && b <= 70 {
          darkInkPixels += 1
        }
      }
    }

    #expect(
      brightWhitePixels >= 20,
      "\(context): expected bright white foreground ink inside Catbird blue chrome, found \(brightWhitePixels) white px (darkInk=\(darkInkPixels))"
    )
    #expect(
      darkInkPixels == 0,
      "\(context): detected \(darkInkPixels) dark/black foreground ink pixel(s) on Catbird blue chrome (white=\(brightWhitePixels)) — black-on-blue regression!"
    )
  }

  /// Measures each control's rendered visual height in points by scanning non-canvas pixels
  /// inside each control's horizontal column.
  private func measureControlVisualHeights(
    cgImage: CGImage,
    controlFramesInPoints: [CGRect],
    scale: CGFloat
  ) throws -> [CGFloat] {
    let width = cgImage.width
    let height = cgImage.height
    let rgba = try extractSRGBPixels(from: cgImage)
    let bgR = Int(rgba[0])
    let bgG = Int(rgba[1])
    let bgB = Int(rgba[2])

    return controlFramesInPoints.map { frame in
      let startX = max(0, Int(floor(frame.minX * scale)))
      let endX = min(width - 1, Int(ceil(frame.maxX * scale)))
      guard endX >= startX else { return 0 }

      var minY = height
      var maxY = -1
      for y in 0..<height {
        let rowOffset = y * width * 4
        for x in startX...endX {
          let off = rowOffset + x * 4
          let dr = abs(Int(rgba[off]) - bgR)
          let dg = abs(Int(rgba[off + 1]) - bgG)
          let db = abs(Int(rgba[off + 2]) - bgB)
          if max(dr, max(dg, db)) > 6 {
            if y < minY { minY = y }
            if y > maxY { maxY = y }
          }
        }
      }

      guard maxY >= minY else { return 0 }
      return CGFloat(maxY - minY + 1) / scale
    }
  }

  /// Reads the OpenType `'wdth'` (`0x77647468`) variation axis value from a `UIFont`.
  private func extractOpenTypeWidthAxis(from font: UIFont) -> Double? {
    let wdthAxisID = 0x7764_7468
    if let variations = CTFontCopyVariation(font as CTFont) as? [NSNumber: NSNumber],
       let value = variations[NSNumber(value: wdthAxisID)] {
      return value.doubleValue
    }
    let attrKey = UIFontDescriptor.AttributeName(rawValue: kCTFontVariationAttribute as String)
    if let raw = font.fontDescriptor.object(forKey: attrKey) as? [AnyHashable: Any] {
      for (key, value) in raw {
        let matchesAxis = (key as? Int == wdthAxisID)
          || ((key as? NSNumber)?.intValue == wdthAxisID)
        guard matchesAxis else { continue }
        if let num = value as? NSNumber { return num.doubleValue }
        if let dbl = value as? Double { return dbl }
        if let intVal = value as? Int { return Double(intVal) }
      }
    }
    return nil
  }

  private func renderAndAudit(
    surface: CatbirdCatalogSurface,
    profile: CatbirdTrapProfile,
    session: CatbirdCatalogSession
  ) async throws -> CatbirdSnapshotOracle.CaptureResult {
    let config = CatbirdCatalogLaunchConfig(
      surface: surface,
      profile: profile,
      inspectorEnabled: false,
      disableAnimations: true,
      hideChrome: true
    )
    session.apply(config: config)
    FontManager.overrideContentSizeCategory = profile.uiContentSizeCategory
    session.appState.fontManager.refreshContentSizeCategory()

    let themeLabel: String
    if config.theme == "dark" {
      themeLabel = config.darkThemeMode == "black" ? "black" : "dim"
    } else {
      themeLabel = config.theme
    }

    let oracleConfig = CatbirdSnapshotOracle.Config(
      viewportSize: profile.viewportSize,
      scale: 2.0,
      userInterfaceStyle: config.preferredColorScheme == .dark ? .dark : .light,
      contentSizeCategory: profile.uiContentSizeCategory,
      layoutDirection: profile.layoutDirection == .rightToLeft ? .rightToLeft : .leftToRight,
      safeAreaInsets: profile.uiSafeAreaInsets
    )

    let auditContext = CatbirdDesignAuditContext(
      surface: surface.rawValue,
      profile: profile.rawValue,
      theme: themeLabel,
      accent: config.accentColor,
      fontStyle: config.fontStyle,
      dynamicType: String(describing: config.dynamicType),
      reduceTransparency: config.reduceTransparency,
      reduceMotion: config.reduceMotion,
      highContrast: config.increaseContrast
    )

    let rootView = CatbirdCatalogSurfaceView(
      surface: surface,
      config: config,
      session: session
    )
    .environment(\.dynamicTypeSize, config.dynamicType)
    .environment(\.layoutDirection, config.layoutDirection)

    return try await CatbirdSnapshotOracle.captureAndAudit(
      rootView,
      config: oracleConfig,
      auditContext: auditContext
    )
  }

  private func verifyBaselineIfPresent(_ result: CatbirdSnapshotOracle.CaptureResult) {
    guard let comparison = result.comparison, !comparison.baselineMissing else { return }
    let stem = "\(result.surface)__\(result.profile)"
    #expect(
      comparison.matched,
      "Visual snapshot regression for \(stem): SSIM=\(comparison.ssim), delta=\(String(format: "%.3f%%", comparison.pixelDeltaRatio * 100)), dimensionMismatch=\(comparison.dimensionMismatch), diff=\(comparison.diffImageURL?.path ?? "none")"
    )
  }

  private func selectedProfiles() -> [CatbirdTrapProfile] {
    if let raw = ProcessInfo.processInfo.environment["CATBIRD_SNAPSHOT_PROFILES"],
       !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      let requested = raw.split(separator: ",").compactMap {
        CatbirdTrapProfile(rawValue: $0.trimmingCharacters(in: .whitespaces))
      }
      if !requested.isEmpty { return requested }
    }
    return CatbirdTrapProfile.allCases
  }

  private func selectedSurfaces() -> [CatbirdCatalogSurface] {
    if let raw = ProcessInfo.processInfo.environment["CATBIRD_SNAPSHOT_SURFACES"],
       !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      let requested = raw.split(separator: ",").compactMap {
        CatbirdCatalogSurface.parse(String($0))
      }
      if !requested.isEmpty { return requested }
    }
    return CatbirdCatalogSurface.allCases
  }

  private func describe(
    _ violations: [CatbirdDesignAuditReport.Violation],
    category: CatbirdDesignAuditReport.Category
  ) -> String {
    violations
      .filter { $0.category == category }
      .map { "\($0.identifier ?? $0.viewClass ?? "View"): \($0.message)" }
      .joined(separator: " | ")
  }
}
#endif
