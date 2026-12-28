//
//  CatbirdQRPassSupport.swift
//  Catbird
//
//  Sky theme indicator and Dark/OLED-safe ImageRenderer export helper for CatbirdQRPassCard.
//

import SwiftUI

#if os(iOS)
  import UIKit
#elseif os(macOS)
  import AppKit
#endif

// MARK: - CatbirdSkyThemeIndicator

/// Accessible six-dot sky theme page indicator with previous/next controls beneath `CatbirdQRPassCard`.
struct CatbirdSkyThemeIndicator: View {
  let selectedTheme: InviteTheme
  let onStep: (Int) -> Void

  @Environment(\.catbirdTheme) private var catbirdTheme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var currentIndex: Int {
    InviteTheme.allCases.firstIndex(of: selectedTheme) ?? 0
  }

  var body: some View {
    HStack(spacing: Space.md) {
      Button {
        onStep(-1)
      } label: {
        Image(systemName: "chevron.left")
          .catbirdSymbol(.compact, weight: .semibold)
          .foregroundStyle(catbirdTheme.text(.tertiary))
          .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(
        Text(
          "Previous Sky Theme",
          comment: "VoiceOver label for stepping to the previous QR pass sky theme."
        )
      )

      HStack(spacing: Space.sm) {
        ForEach(InviteTheme.allCases) { theme in
          let isSelected = theme == selectedTheme
          Circle()
            .fill(isSelected ? catbirdTheme.accentChrome : catbirdTheme.border(.prominent))
            .frame(width: isSelected ? Space.sm : 6, height: isSelected ? Space.sm : 6)
            .catbirdAnimation(MotionIntent.instant, value: selectedTheme)
        }
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(
        Text(
          "Sky Theme",
          comment: "VoiceOver label for the QR pass sky theme selector."
        )
      )
      .accessibilityValue(
        Text(
          "\(selectedTheme.displayName), \(currentIndex + 1) of \(InviteTheme.allCases.count)",
          comment: "VoiceOver value announcing the selected sky theme and its position."
        )
      )
      .accessibilityAdjustableAction { direction in
        switch direction {
        case .increment:
          onStep(1)
        case .decrement:
          onStep(-1)
        @unknown default:
          break
        }
      }

      Button {
        onStep(1)
      } label: {
        Image(systemName: "chevron.right")
          .catbirdSymbol(.compact, weight: .semibold)
          .foregroundStyle(catbirdTheme.text(.tertiary))
          .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(
        Text(
          "Next Sky Theme",
          comment: "VoiceOver label for stepping to the next QR pass sky theme."
        )
      )
    }
  }
}

// MARK: - CatbirdQRPassExportRequest

/// Parameters for off-body `ImageRenderer` export of a `CatbirdQRPassCard`.
struct CatbirdQRPassExportRequest {
  let title: String
  let subtitle: String
  let footerText: String
  let theme: InviteTheme
  let qrImage: PlatformImage?
  let preloadedAvatar: PlatformImage?
  let displayScale: CGFloat
  let fontManager: FontManager
  let moderationPolicy: ModerationPolicy
}

// MARK: - CatbirdQRPassRenderer

/// Off-body `ImageRenderer` helper producing high-contrast pass exports across Light, Dim, and OLED modes.
@MainActor
enum CatbirdQRPassRenderer {
  static let exportWidth: CGFloat = 332

  static func renderPassImage(_ request: CatbirdQRPassExportRequest) -> PlatformImage? {
    let card = CatbirdQRPassCard(
      title: request.title,
      subtitle: request.subtitle,
      footerText: request.footerText,
      theme: request.theme,
      qrImage: request.qrImage,
      preloadedAvatar: request.preloadedAvatar,
      isExporting: true
    )
    .frame(width: exportWidth)
    .padding(Space.lg)
    .environment(\.fontManager, request.fontManager)
    .environment(\.moderationPolicy, request.moderationPolicy)
    .environment(\.colorScheme, .light)
    .dynamicTypeSize(.large)

    let renderer = ImageRenderer(content: card)
    renderer.scale = max(request.displayScale, 2.0)
    #if os(iOS)
      return renderer.uiImage
    #elseif os(macOS)
      return renderer.nsImage
    #else
      return nil
    #endif
  }
}
