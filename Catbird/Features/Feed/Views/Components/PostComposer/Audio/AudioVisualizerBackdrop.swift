//
//  AudioVisualizerBackdrop.swift
//  Catbird
//
//  Export backdrop presets and styling shelf for the Post Composer Audio Visualizer studio.
//

import SwiftUI

enum AudioVisualizerBackdrop: String, CaseIterable, Identifiable, Sendable {
  case catbirdBlue
  case slate
  case obsidian
  case warmPaper

  var id: String { rawValue }

  var displayName: LocalizedStringResource {
    switch self {
    case .catbirdBlue:
      return "Catbird Blue"
    case .slate:
      return "Slate"
    case .obsidian:
      return "Obsidian"
    case .warmPaper:
      return "Warm Paper"
    }
  }

  /// Background color derived from `CatbirdThemeColors` tokens so preview and video export match.
  var backgroundColor: Color {
    let lightPalette = CatbirdThemeColors.resolve(colorScheme: .light, accent: .catbird)
    switch self {
    case .catbirdBlue:
      return lightPalette.accentChrome
    case .slate:
      return lightPalette.text(.secondary)
    case .obsidian:
      return lightPalette.text(.primary)
    case .warmPaper:
      return lightPalette.surface(.grouped)
    }
  }

  /// High-contrast foreground color for waveform bars, avatar ring, timer, and handle.
  var foregroundColor: Color {
    let lightPalette = CatbirdThemeColors.resolve(colorScheme: .light, accent: .catbird)
    switch self {
    case .catbirdBlue, .slate, .obsidian:
      return lightPalette.onAccent
    case .warmPaper:
      return lightPalette.text(.primary)
    }
  }

  /// Whether the circular swatch needs a hairline border to stand out against light surfaces.
  var needsSwatchBorder: Bool {
    self == .warmPaper
  }
}

struct AudioVisualizerExportShelf: View {
  @Environment(\.catbirdTheme) private var theme

  @Binding var selectedBackdrop: AudioVisualizerBackdrop
  @Binding var showProfilePictureOverlay: Bool

  var body: some View {
    VStack(spacing: 0) {
      Divider()

      VStack(spacing: Space.lg) {
        HStack(spacing: Space.md) {
          Text("Backdrop")
            .appFont(AppTextRole.headline)
            .foregroundStyle(theme.text(.primary))

          Spacer(minLength: Space.sm)

          HStack(spacing: Space.xs) {
            ForEach(AudioVisualizerBackdrop.allCases) { backdrop in
              swatchButton(for: backdrop)
            }
          }
        }

        Toggle(isOn: $showProfilePictureOverlay) {
          Text("Profile Picture Overlay")
            .appFont(AppTextRole.headline)
            .foregroundStyle(theme.text(.primary))
        }
        .tint(theme.accentChrome)
      }
      .padding(.horizontal, Space.screenMargin)
      .padding(.vertical, Space.xl)
    }
  }

  private func swatchButton(for backdrop: AudioVisualizerBackdrop) -> some View {
    let isSelected = selectedBackdrop == backdrop

    return Button {
      selectedBackdrop = backdrop
    } label: {
      ZStack {
        if isSelected {
          Circle()
            .strokeBorder(theme.accentChrome, lineWidth: Space.hairline)
            .frame(width: ControlHeight.md, height: ControlHeight.md)
        }

        Circle()
          .fill(backdrop.backgroundColor)
          .frame(width: AvatarSize.sm, height: AvatarSize.sm)

        if backdrop.needsSwatchBorder {
          Circle()
            .strokeBorder(theme.border(.prominent), lineWidth: Space.hairline)
            .frame(width: AvatarSize.sm, height: AvatarSize.sm)
        }
      }
      .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
      .contentShape(Circle())
      .catbirdAnimation(Motion.instant, value: isSelected)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(Text(backdrop.displayName))
    .accessibilityAddTraits(isSelected ? [.isSelected] : [])
  }
}
