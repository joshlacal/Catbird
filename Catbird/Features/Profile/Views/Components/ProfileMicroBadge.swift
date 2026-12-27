//
//  ProfileMicroBadge.swift
//  Catbird
//
//  Shared compact metadata badge for profile handle rows (Follows you, Muted, Newskie).
//  Continuous `Radius.xs` corners, `Space.xs` horizontal / `Space.hairline` vertical padding,
//  and semantic `CatbirdThemeColors` across Light, Dim, True Black, and High Contrast modes.
//

import SwiftUI

struct ProfileMicroBadge: View {
  private let text: Text
  private let systemImage: String?
  private let tone: CatbirdTone

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.colorSchemeContrast) private var contrast

  private var increased: Bool { theme.isHighContrast || contrast == .increased }

  init(
    _ text: LocalizedStringKey,
    systemImage: String? = nil,
    tone: CatbirdTone = .neutral
  ) {
    self.init(Text(text), systemImage: systemImage, tone: tone)
  }

  init(
    _ text: Text,
    systemImage: String? = nil,
    tone: CatbirdTone = .neutral
  ) {
    self.text = text
    self.systemImage = systemImage
    self.tone = tone
  }

  private var backgroundColor: Color {
    theme.isDark ? theme.surface(.elevated) : theme.surface(.card)
  }

  private var iconColor: Color {
    switch tone {
    case .neutral: theme.text(.secondary)
    case .info, .accent: theme.accentText
    case .success, .warning, .danger: tone.color(in: theme)
    }
  }

  private var textColor: Color {
    switch tone {
    case .neutral: theme.text(.secondary)
    case .info, .accent: theme.accentText
    case .success, .warning, .danger: theme.text(.primary)
    }
  }

  private var borderColor: Color {
    if increased {
      return tone == .neutral ? theme.border(.prominent) : tone.color(in: theme)
    }
    return theme.border(.subtle)
  }

  private var showsBorder: Bool {
    increased || theme.isTrueBlack
  }

  var body: some View {
    HStack(spacing: Space.xs) {
      if let systemImage {
        Image(systemName: systemImage)
          .foregroundStyle(iconColor)
          .accessibilityHidden(true)
      }
      text
        .lineLimit(1)
        .foregroundStyle(textColor)
    }
    .appFont(AppTextRole.caption)
    .padding(.horizontal, Space.xs)
    .padding(.vertical, Space.hairline)
    .background {
      Radius.xs.shape
        .fill(backgroundColor)
        .overlay {
          if showsBorder {
            Radius.xs.shape
              .strokeBorder(borderColor, lineWidth: 1)
          }
        }
    }
  }
}

#if DEBUG
  #Preview("ProfileMicroBadge") {
    HStack(spacing: Space.sm) {
      ProfileMicroBadge(Text(verbatim: "Follows you"))
      ProfileMicroBadge(Text(verbatim: "Muted"), systemImage: "speaker.slash")
      ProfileMicroBadge(Text(verbatim: "New"), systemImage: "leaf.fill", tone: .success)
    }
    .padding(Space.screenMargin)
    .previewWithMockEnvironment()
  }
#endif
