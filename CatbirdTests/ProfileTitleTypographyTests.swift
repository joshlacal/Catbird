#if os(iOS) && compiler(>=6.2)
import CoreText
import SwiftUI
import Testing
import UIKit

@testable import Catbird

@Suite("Profile title wide typography", .serialized)
@MainActor
struct ProfileTitleTypographyTests {
  @Test("Defines inlineNavigationTitle and profileDisplayName roles with expected metrics and modifier preservation")
  func roleMetricsAndModifierPreservation() {
    let inlineRole = AppTextRole.inlineNavigationTitle
    #expect(inlineRole.kind == .headline)
    #expect(inlineRole.baseSize == Typography.Size.headline)
    #expect(inlineRole.defaultWeight == .semibold)
    #expect(inlineRole.weightOverride == nil)
    #expect(inlineRole.widthPercent == CGFloat(NavigationFontConfig.inlineTitleWidthPercent))
    #expect(inlineRole.widthPercent == 120)
    #expect(inlineRole.trackingEm == 0)
    #expect(inlineRole.textStyle == .headline)

    let profileRole = AppTextRole.profileDisplayName
    #expect(profileRole.kind == .title2)
    #expect(profileRole.baseSize == Typography.Size.title2)
    #expect(profileRole.weightOverride == .bold)
    #expect(profileRole.widthPercent == 115)
    #expect(profileRole.trackingEm == -0.015)
    #expect(profileRole.textStyle == .title2)

    // Chained overrides must preserve explicit width and tracking overrides.
    let heavyProfile = profileRole.weight(.heavy)
    #expect(heavyProfile.weightOverride == .heavy)
    #expect(heavyProfile.widthPercent == 115)
    #expect(heavyProfile.trackingEm == -0.015)

    let roundedProfile = profileRole.design(.rounded)
    #expect(roundedProfile.designOverride == .rounded)
    #expect(roundedProfile.widthPercent == 115)
    #expect(roundedProfile.trackingEm == -0.015)

    let tabularInline = inlineRole.monospacedDigits()
    #expect(tabularInline.usesMonospacedDigits)
    #expect(tabularInline.widthPercent == 120)
    #expect(tabularInline.trackingEm == 0)

    // Base role list remains unchanged for callers iterating Kind.allCases.
    #expect(AppTextRole.allCases.count == AppTextRole.Kind.allCases.count)
  }

  @Test("Variable system font applies progressive OpenType wdth expansion and respects maxContentSizeCategory")
  func variableFontAppliesWidthAxesAndDynamicTypeCap() throws {
    let standard = UIFont.variableSystemFont(
      size: Typography.Size.title2,
      weightValue: 700,
      width: 100,
      scaledFor: nil
    )
    let restrained = UIFont.variableSystemFont(
      size: Typography.Size.title2,
      weightValue: 700,
      width: AppTextRole.profileDisplayName.widthPercent,
      scaledFor: nil
    )
    let inlineWide = UIFont.variableSystemFont(
      size: Typography.Size.title2,
      weightValue: 700,
      width: AppTextRole.inlineNavigationTitle.widthPercent,
      scaledFor: nil
    )
    let displayWide = UIFont.variableSystemFont(
      size: Typography.Size.title2,
      weightValue: 700,
      width: AppTextRole.display.widthPercent,
      scaledFor: nil
    )

    let sample = "Reuters"
    let width100 = (sample as NSString).size(withAttributes: [.font: standard]).width
    let width115 = (sample as NSString).size(withAttributes: [.font: restrained]).width
    let width120 = (sample as NSString).size(withAttributes: [.font: inlineWide]).width
    let width125 = (sample as NSString).size(withAttributes: [.font: displayWide]).width

    #expect(width115 > width100)
    #expect(width120 > width115)
    #expect(width125 >= width120)

    // Verify OpenType 'wdth' variation axis survives UIFontMetrics Dynamic Type scaling.
    let scaledProfile = UIFont.variableSystemFont(
      size: Typography.Size.title2,
      weightValue: 700,
      width: AppTextRole.profileDisplayName.widthPercent,
      scaledFor: .title2,
      maxContentSizeCategory: .accessibilityMedium
    )
    let wdthAxisID: Int = 0x77647468
    let variations = try #require(
      CTFontCopyVariation(scaledProfile as CTFont) as? [Int: Double]
    )
    let actualWidth = try #require(variations[wdthAxisID])
    #expect(abs(actualWidth - 115.0) < 0.5)

    // Verify Dynamic Type cap clamps large accessibility sizes.
    let previousOverride = FontManager.overrideContentSizeCategory
    FontManager.overrideContentSizeCategory = .accessibilityExtraExtraExtraLarge
    defer { FontManager.overrideContentSizeCategory = previousOverride }

    let uncapped = UIFont.variableSystemFont(
      size: Typography.Size.title2,
      weightValue: 700,
      width: AppTextRole.profileDisplayName.widthPercent,
      scaledFor: .title2,
      maxContentSizeCategory: nil
    )
    let capped = UIFont.variableSystemFont(
      size: Typography.Size.title2,
      weightValue: 700,
      width: AppTextRole.profileDisplayName.widthPercent,
      scaledFor: .title2,
      maxContentSizeCategory: .extraExtraLarge
    )
    #expect(capped.pointSize < uncapped.pointSize)
  }

  @Test("Renders collapsed nav title and short/multi-line profile headers cleanly in Light and Dim Dark modes")
  func rendersProfileTitleSnapshotsInLightAndDimModes() async throws {
    let fontManager = FontManager()
    fontManager.fontStyle = "system"
    fontManager.fontSize = "default"
    fontManager.dynamicTypeEnabled = false

    let lightTheme = CatbirdThemeColors.resolve(
      colorScheme: .light,
      darkThemeMode: .dim,
      accent: .catbird,
      isHighContrast: false
    )
    let dimTheme = CatbirdThemeColors.resolve(
      colorScheme: .dark,
      darkThemeMode: .dim,
      accent: .catbird,
      isHighContrast: false
    )

    let lightHeight = try await renderSnapshot(
      name: "profile-wide-titles-light.png",
      colorScheme: .light,
      theme: lightTheme,
      fontManager: fontManager
    )
    let dimHeight = try await renderSnapshot(
      name: "profile-wide-titles-dim.png",
      colorScheme: .dark,
      theme: dimTheme,
      fontManager: fontManager
    )

    // Ensure multi-line wrapping expanded cleanly without collapsing or exploding vertically.
    #expect(lightHeight > 220 && lightHeight < 560)
    #expect(abs(lightHeight - dimHeight) < 2)
  }

  private func renderSnapshot(
    name: String,
    colorScheme: ColorScheme,
    theme: CatbirdThemeColors,
    fontManager: FontManager
  ) async throws -> CGFloat {
    let preview = ProfileTitleSpecimenView()
      .environment(\.fontManager, fontManager)
      .environment(\.catbirdTheme, theme)
      .environment(\.colorScheme, colorScheme)

    let host = UIHostingController(rootView: preview)
    host.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light
    host.view.backgroundColor = UIColor(theme.surface(.canvas))

    let width: CGFloat = 390
    let targetSize = host.sizeThatFits(in: CGSize(width: width, height: UIView.layoutFittingCompressedSize.height))
    let height = max(ceil(targetSize.height), 280)

    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: height))
    window.overrideUserInterfaceStyle = colorScheme == .dark ? .dark : .light
    window.rootViewController = host
    window.isHidden = false
    defer { window.isHidden = true }

    host.view.frame = CGRect(x: 0, y: 0, width: width, height: height)
    host.view.setNeedsLayout()
    host.view.layoutIfNeeded()
    try await Task.sleep(for: .milliseconds(50))
    host.view.layoutIfNeeded()

    let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height))
    let image = renderer.image { _ in
      host.view.drawHierarchy(in: host.view.bounds, afterScreenUpdates: true)
    }
    let pngData = try #require(image.pngData())
    Attachment.record(pngData, named: name)
    return height
  }
}

private struct ProfileTitleSpecimenView: View {
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    VStack(alignment: .leading, spacing: Space.lg) {
      // 1. Collapsed inline navigation bar title (wdth = 120, matching native inline bars)
      VStack(alignment: .leading, spacing: Space.xs) {
        Text("COLLAPSED NAV BAR TITLE (120% WDTH, 17PT SEMIBOLD)")
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))

        HStack {
          Image(systemName: "chevron.left")
            .appFont(AppTextRole.headline)
            .foregroundStyle(theme.text(.primary))
          Spacer()
          Text("Reuters")
            .appFont(AppTextRole.inlineNavigationTitle)
            .lineLimit(1)
            .foregroundStyle(theme.text(.primary))
          Spacer()
          Image(systemName: "ellipsis")
            .appFont(AppTextRole.headline)
            .foregroundStyle(theme.text(.primary))
        }
        .padding(.horizontal, Space.md)
        .padding(.vertical, Space.sm)
        .background(theme.surface(.elevated))
        .catbirdClip(.md)
      }

      // 2. Short profile header display name (wdth = 115, 22pt bold, -0.015em)
      VStack(alignment: .leading, spacing: Space.xs) {
        Text("PROFILE HEADER — SHORT (115% WDTH, 22PT BOLD)")
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))

        VStack(alignment: .leading, spacing: Space.xs) {
          HStack(spacing: Space.xs) {
            Text("Reuters")
              .appFont(AppTextRole.profileDisplayName)
              .lineLimit(nil)
              .fixedSize(horizontal: false, vertical: true)
              .foregroundStyle(theme.text(.primary))

            VerificationBadgeView(kind: .regular)
              .appFont(AppTextRole.title3)
          }
          Text(verbatim: "@reuters.com")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
        }
      }

      // 3. Long multi-line profile header display name with emojis + badges
      VStack(alignment: .leading, spacing: Space.xs) {
        Text("PROFILE HEADER — LONG MULTI-LINE WITH EMOJI (115% WDTH)")
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))

        VStack(alignment: .leading, spacing: Space.xs) {
          HStack(spacing: Space.xs) {
            Text("🌊✨ BirdLife Marine Conservation & Seabird Tracking Network 🐧🪶")
              .appFont(AppTextRole.profileDisplayName)
              .lineLimit(nil)
              .fixedSize(horizontal: false, vertical: true)
              .foregroundStyle(theme.text(.primary))

            VerificationBadgeView(kind: .trustedVerifier)
              .appFont(AppTextRole.title3)
            AutomationBadgeView(size: 18, relativeTo: .title2)
              .layoutPriority(1)
          }
          Text(verbatim: "@birdlifemarine.bsky.social")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
        }
      }

      // 4. Feed row comparison (remains 100% standard width)
      VStack(alignment: .leading, spacing: Space.xs) {
        Text("FEED ROW COMPARISON (100% STANDARD WIDTH)")
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))

        HStack(spacing: Space.xs) {
          Text("Reuters")
            .appFont(AppTextRole.headline.weight(.bold))
            .foregroundStyle(theme.text(.primary))
          Text(verbatim: "@reuters.com · 5m")
            .appFont(AppTextRole.subheadline)
            .foregroundStyle(theme.text(.secondary))
        }
      }
    }
    .padding(Space.lg)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(theme.surface(.canvas))
  }
}
#endif
