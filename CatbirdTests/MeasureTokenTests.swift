import Foundation
import SwiftUI
import Testing
#if os(iOS)
import UIKit
#endif
@testable import Catbird

@Suite("Measure tokens and macOS reading-body scale", .serialized)
struct MeasureTokenTests {

  // MARK: - Pure Formula & Spec Parity

  @Test("iPad default 17pt body resolves exact 4pt-snapped measure widths across all roles")
  func iPadDefaultWidths() {
    #expect(Measure.width(for: .feed, bodyPointSize: 17) == 596)
    #expect(Measure.width(for: .prose, bodyPointSize: 17) == 560)
    #expect(Measure.width(for: .form, bodyPointSize: 17) == 500)
    #expect(Measure.width(for: .wide, bodyPointSize: 17) == 720)
  }

  @Test("iPad small 14.45pt body clamps cleanly to role minimums")
  func iPadSmallWidths() {
    let smallBody: CGFloat = Typography.Size.body * 0.85
    #expect(abs(smallBody - 14.45) < 0.001)
    #expect(Measure.width(for: .feed, bodyPointSize: smallBody) == 520)
    #expect(Measure.width(for: .prose, bodyPointSize: smallBody) == 480)
    #expect(Measure.width(for: .form, bodyPointSize: smallBody) == 440)
    #expect(Measure.width(for: .wide, bodyPointSize: smallBody) == 720)
  }

  @Test("iPad large 19.55pt body scales proportionally on the 4pt grid")
  func iPadLargeWidths() {
    let largeBody: CGFloat = Typography.Size.body * 1.15
    #expect(abs(largeBody - 19.55) < 0.001)
    #expect(Measure.width(for: .feed, bodyPointSize: largeBody) == 676)
    #expect(Measure.width(for: .prose, bodyPointSize: largeBody) == 640)
    #expect(Measure.width(for: .form, bodyPointSize: largeBody) == 560)
    #expect(Measure.width(for: .wide, bodyPointSize: largeBody) == 800)
  }

  @Test("iPad AX1 28pt body clamps cleanly to role maximums")
  func iPadAX1Widths() {
    #expect(Measure.width(for: .feed, bodyPointSize: 28) == 740)
    #expect(Measure.width(for: .prose, bodyPointSize: 28) == 680)
    #expect(Measure.width(for: .form, bodyPointSize: 28) == 560)
    #expect(Measure.width(for: .wide, bodyPointSize: 28) == 800)
  }

  @Test("macOS 15pt reading body resolves exact widths for both nominal 15pt and 17 * 0.882")
  func macOSReadingBodyWidths() {
    let scaledMacBody = Typography.Size.body * FontManager.macOSReadingBodyScale
    for bodyPt in [CGFloat(15), scaledMacBody] {
      #expect(Measure.width(for: .feed, bodyPointSize: bodyPt) == 536)
      #expect(Measure.width(for: .prose, bodyPointSize: bodyPt) == 496)
      #expect(Measure.width(for: .form, bodyPointSize: bodyPt) == 444)
      #expect(Measure.width(for: .wide, bodyPointSize: bodyPt) == 720)
    }
  }

  @Test("Tight and relaxed line spacing apply +/-1.5em delta at threshold boundaries")
  func lineSpacingCompensation() {
    // Tight (<= 0.85 -> -1.5em)
    #expect(Measure.width(for: .feed, bodyPointSize: 17, lineSpacingMultiplier: 0.8) == 572)
    #expect(Measure.width(for: .feed, bodyPointSize: 17, lineSpacingMultiplier: 0.85) == 572)
    #expect(Measure.width(for: .prose, bodyPointSize: 17, lineSpacingMultiplier: 0.8) == 532)
    #expect(Measure.width(for: .form, bodyPointSize: 17, lineSpacingMultiplier: 0.8) == 476)
    #expect(Measure.width(for: .wide, bodyPointSize: 17, lineSpacingMultiplier: 0.8) == 720)

    // Normal (0.85 < m < 1.2 -> 0em)
    #expect(Measure.width(for: .feed, bodyPointSize: 17, lineSpacingMultiplier: 0.86) == 596)
    #expect(Measure.width(for: .feed, bodyPointSize: 17, lineSpacingMultiplier: 1.0) == 596)
    #expect(Measure.width(for: .feed, bodyPointSize: 17, lineSpacingMultiplier: 1.19) == 596)

    // Relaxed (>= 1.2 -> +1.5em)
    #expect(Measure.width(for: .feed, bodyPointSize: 17, lineSpacingMultiplier: 1.2) == 624)
    #expect(Measure.width(for: .feed, bodyPointSize: 17, lineSpacingMultiplier: 1.3) == 624)
    #expect(Measure.width(for: .prose, bodyPointSize: 17, lineSpacingMultiplier: 1.3) == 584)
    #expect(Measure.width(for: .form, bodyPointSize: 17, lineSpacingMultiplier: 1.3) == 524)
    #expect(Measure.width(for: .wide, bodyPointSize: 17, lineSpacingMultiplier: 1.3) == 748)
  }

  @Test("All roles stay clamped to [minPt, maxPt], snapped to 4pt, and monotonic across body sizes")
  func gridAndMonotonicityInvariants() {
    for role in MeasureRole.allCases {
      let spec = Measure.spec(for: role)
      for multiplier in [CGFloat(0.8), 1.0, 1.3] {
        var previous: CGFloat = 0
        for pt in stride(from: CGFloat(10), through: CGFloat(60), by: 1) {
          let width = Measure.width(for: role, bodyPointSize: pt, lineSpacingMultiplier: multiplier)
          #expect(width >= spec.minPt && width <= spec.maxPt)
          #expect(width.truncatingRemainder(dividingBy: Space.xs) == 0)
          #expect(width >= previous)
          previous = width
        }
      }
    }
  }

  // MARK: - Option A Role Scale Split & FontManager Integration

  @Test("Only AppTextRole.body opts into the macOS reading-body scale; chrome roles stay on 0.765")
  func roleReadingBodyScaleClassification() {
    #expect(FontManager.macOSChromeScale == 0.765)
    #expect(FontManager.macOSReadingBodyScale == 0.882)
    #expect(AppTextRole.body.usesReadingBodyScale)
    #expect(AppTextRole.body.weight(.semibold).usesReadingBodyScale)
    for role in AppTextRole.allCases where role.kind != .body {
      #expect(!role.usesReadingBodyScale, "Role \(role.kind.rawValue) should use chrome scale")
    }
  }

  #if os(macOS) && !targetEnvironment(macCatalyst)
  @Test("Native macOS splits reading body (~15pt, 0.882x) from UI chrome (~13pt, 0.765x)")
  func macOSReadingBodyVsChromeScale() {
    let fontManager = FontManager()
    #expect(abs(fontManager.sizeScale - 0.765) < 0.0001)
    #expect(abs(fontManager.readingBodySizeScale - 0.882) < 0.0001)
    #expect(abs(fontManager.sizeScale(for: .body) - 0.882) < 0.0001)
    #expect(abs(fontManager.sizeScale(for: .headline) - 0.765) < 0.0001)
    #expect(abs(fontManager.sizeScale(for: .caption) - 0.765) < 0.0001)
    #expect(abs(fontManager.effectiveBodyPointSize() - Typography.Size.body * 0.882) < 0.001)
    #expect(Measure.width(for: .feed, fontManager: fontManager) == 536)
    #expect(Measure.width(for: .prose, fontManager: fontManager) == 496)
    #expect(Measure.width(for: .form, fontManager: fontManager) == 444)
    #expect(Measure.width(for: .wide, fontManager: fontManager) == 720)
  }
  #endif

  #if os(iOS) && !targetEnvironment(macCatalyst)
  @MainActor
  @Test("FontManager effectiveBodyPointSize and Measure.width respond to size, line spacing, and Dynamic Type")
  func iOSFontManagerMeasureResolution() {
    let fontManager = FontManager()
    let metrics = UIFontMetrics(forTextStyle: .body)
    let ax1Cap = UIFont.preferredFont(
      forTextStyle: .body,
      compatibleWith: UITraitCollection(preferredContentSizeCategory: .accessibilityMedium)
    ).pointSize
    func expectedScaledBodyPt(_ baseSize: CGFloat, category: UIContentSizeCategory) -> CGFloat {
      metrics.scaledFont(
        for: UIFont.systemFont(ofSize: baseSize),
        maximumPointSize: ax1Cap,
        compatibleWith: UITraitCollection(preferredContentSizeCategory: category)
      ).pointSize
    }

    // Default 17pt at .large
    #expect(abs(fontManager.effectiveBodyPointSize(for: .large) - 17.0) < 0.01)
    #expect(Measure.width(for: .feed, fontManager: fontManager, contentSizeCategory: .large) == 596)
    #expect(Measure.width(for: .prose, fontManager: fontManager, contentSizeCategory: .large) == 560)
    #expect(Measure.width(for: .form, fontManager: fontManager, contentSizeCategory: .large) == 500)
    #expect(Measure.width(for: .wide, fontManager: fontManager, contentSizeCategory: .large) == 720)

    // Small & large app font sizes with Dynamic Type ON (matches UIFontMetrics rounding)
    fontManager.fontSize = "small"
    let expectedSmallDT = expectedScaledBodyPt(Typography.Size.body * 0.85, category: .large)
    #expect(abs(fontManager.effectiveBodyPointSize(for: .large) - expectedSmallDT) < 0.01)
    #expect(Measure.width(for: .feed, fontManager: fontManager, contentSizeCategory: .large) == 520)

    fontManager.fontSize = "large"
    let expectedLargeDT = expectedScaledBodyPt(Typography.Size.body * 1.15, category: .large)
    let expectedLargeFeed = Measure.width(for: .feed, bodyPointSize: expectedLargeDT)
    #expect(abs(fontManager.effectiveBodyPointSize(for: .large) - expectedLargeDT) < 0.01)
    #expect(Measure.width(for: .feed, fontManager: fontManager, contentSizeCategory: .large) == expectedLargeFeed)
    #expect(expectedLargeFeed > 596)

    // Line spacing compensation through FontManager
    fontManager.fontSize = "default"
    fontManager.lineSpacing = "tight"
    #expect(Measure.width(for: .feed, fontManager: fontManager, contentSizeCategory: .large) == 572)
    fontManager.lineSpacing = "relaxed"
    #expect(Measure.width(for: .feed, fontManager: fontManager, contentSizeCategory: .large) == 624)
    fontManager.lineSpacing = "normal"

    // Dynamic Type AX1 and maxDynamicTypeSize cap
    let expectedAX1DT = expectedScaledBodyPt(Typography.Size.body, category: .accessibilityMedium)
    #expect(abs(fontManager.effectiveBodyPointSize(for: .accessibilityMedium) - expectedAX1DT) < 0.01)
    #expect(Measure.width(for: .feed, fontManager: fontManager, contentSizeCategory: .accessibilityMedium) == 740)
    #expect(Measure.width(for: .prose, fontManager: fontManager, contentSizeCategory: .accessibilityMedium) == 680)
    #expect(Measure.width(for: .form, fontManager: fontManager, contentSizeCategory: .accessibilityMedium) == 560)
    #expect(Measure.width(for: .wide, fontManager: fontManager, contentSizeCategory: .accessibilityMedium) == 800)

    // Default maxDynamicTypeSize is accessibility1 (AX1 cap), so AX3 clamps to ax1Cap (28pt)
    #expect(abs(fontManager.effectiveBodyPointSize(for: .accessibilityExtraLarge) - ax1Cap) < 0.01)

    // Disabling Dynamic Type keeps exact unrounded base sizes (even at accessibility categories)
    fontManager.dynamicTypeEnabled = false
    #expect(abs(fontManager.effectiveBodyPointSize(for: .accessibilityMedium) - 17.0) < 0.01)
    #expect(Measure.width(for: .feed, fontManager: fontManager, contentSizeCategory: .accessibilityMedium) == 596)

    fontManager.fontSize = "small"
    #expect(abs(fontManager.effectiveBodyPointSize(for: .large) - 14.45) < 0.01)
    #expect(Measure.width(for: .feed, fontManager: fontManager, contentSizeCategory: .large) == 520)

    fontManager.fontSize = "large"
    #expect(abs(fontManager.effectiveBodyPointSize(for: .large) - 19.55) < 0.01)
    #expect(Measure.width(for: .feed, fontManager: fontManager, contentSizeCategory: .large) == 676)
  }

  #if DEBUG
  @MainActor
  @Test("SwiftUI Measure and UIKit NativeFeedRow resolve identical body sizes and feed lane widths")
  func swiftUIAndNativeFeedRowParity() {
    #expect(FeedRowMetrics.maxRegularWidthContent == 596)

    let previousOverride = FontManager.overrideContentSizeCategory
    defer {
      FontManager.overrideContentSizeCategory = previousOverride
      AppUIFont.clearCache()
    }

    let cases: [(size: String, spacing: String, category: UIContentSizeCategory)] = [
      ("small", "normal", .large),
      ("default", "normal", .large),
      ("large", "normal", .large),
      ("default", "tight", .large),
      ("default", "relaxed", .large),
      ("default", "normal", .accessibilityMedium),
    ]

    for entry in cases {
      FontManager.overrideContentSizeCategory = entry.category
      AppUIFont.clearCache()

      let fontManager = FontManager()
      fontManager.fontSize = entry.size
      fontManager.lineSpacing = entry.spacing

      let typography = FeedRowTypography.resolved(
        fontManager: fontManager,
        boldText: false,
        contentSize: entry.category
      )
      let swiftUIBodyPt = fontManager.effectiveBodyPointSize(
        for: CrossPlatformContentSizeCategory(from: entry.category)
      )
      #expect(abs(typography.body.pointSize - swiftUIBodyPt) < 0.001)

      let nativeLaneWidth = FeedRowMetrics.regularWidthContent(
        for: typography.body.pointSize,
        lineSpacingMultiplier: fontManager.activeTypographySnapshot.lineSpacingMultiplier
      )
      let swiftUILaneWidth = Measure.width(
        for: .feed,
        fontManager: fontManager,
        contentSize: entry.category
      )
      #expect(nativeLaneWidth == swiftUILaneWidth)
    }
  }
  #endif
  #endif
}
