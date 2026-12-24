//
//  CatbirdChip.swift
//  Catbird
//
//  Capsule tonal chip backed by `@Environment(\.catbirdTheme)`.
//  Selected chips fill with `theme.accentChrome` (deepening automatically under High Contrast)
//  and `theme.onAccent` foreground; unselected chips use `theme.accentText` on a soft accent wash.
//  Interactive chips get a real 44pt hit target inside the Button label.
//

import SwiftUI

enum CatbirdChipSize: CaseIterable, Sendable {
  case sm, md

  var height: CGFloat { self == .sm ? ControlHeight.sm - Space.xs : ControlHeight.sm }
  var textRole: AppTextRole { self == .sm ? .caption.weight(.semibold) : .footnote.weight(.semibold) }
}

struct CatbirdChip: View {
  let title: Text
  var systemImage: String?
  var isSelected = false
  var size: CatbirdChipSize = .md
  var haptic = true
  var action: (() -> Void)?

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.colorSchemeContrast) private var contrast

  private var increased: Bool { theme.isHighContrast || contrast == .increased }

  init(
    title: LocalizedStringKey,
    systemImage: String? = nil,
    isSelected: Bool = false,
    size: CatbirdChipSize = .md,
    haptic: Bool = true,
    action: (() -> Void)? = nil
  ) {
    self.init(
      title: Text(title),
      systemImage: systemImage,
      isSelected: isSelected,
      size: size,
      haptic: haptic,
      action: action
    )
  }

  init(
    title: Text,
    systemImage: String? = nil,
    isSelected: Bool = false,
    size: CatbirdChipSize = .md,
    haptic: Bool = true,
    action: (() -> Void)? = nil
  ) {
    self.title = title
    self.systemImage = systemImage
    self.isSelected = isSelected
    self.size = size
    self.haptic = haptic
    self.action = action
  }

  var body: some View {
    if let action {
      Button {
        if self.haptic {
          Self.triggerSelectionHaptic()
        }
        action()
      } label: {
        // The hit target must live inside the label: a Button only hit-tests its label.
        #if os(macOS)
          chip.catbirdMinHitTarget()
        #else
          chip
            .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
            .contentShape(Rectangle())
        #endif
      }
      .buttonStyle(.plain)
      .accessibilityAddTraits(isSelected ? .isSelected : [])
    } else {
      chip
    }
  }

  @ViewBuilder
  private var chip: some View {
    let tonalOpacity = theme.isDark ? (increased ? 0.22 : 0.14) : (increased ? 0.10 : 0.08)
    HStack(spacing: Space.xs) {
      if let systemImage {
        Image(systemName: systemImage).accessibilityHidden(true)
      }
      title.lineLimit(1)
    }
    .appFont(size.textRole)
    .foregroundStyle(isSelected ? theme.onAccent : theme.accentText)
    .padding(.horizontal, size == .sm ? Space.sm : Space.md)
    .frame(minHeight: size.height)
    .background(
      Capsule(style: .continuous)
        .fill(
          isSelected
            ? theme.accentChrome
            : theme.accentChrome.opacity(tonalOpacity)
        )
    )
    .overlay {
      if increased && !isSelected {
        Capsule(style: .continuous)
          .strokeBorder(theme.accentText.opacity(0.45), lineWidth: 1)
      }
    }
    .catbirdAnimation(MotionIntent.instant, value: isSelected)
  }

  private static func triggerSelectionHaptic() {
    #if os(iOS)
    PlatformHaptics.selection()
    #endif
  }
}

#Preview("Chips") {
  HStack {
    CatbirdChip(title: Text(verbatim: "Following"), isSelected: true, action: {})
    CatbirdChip(title: Text(verbatim: "Popular"), systemImage: "flame", action: {})
    CatbirdChip(title: Text(verbatim: "Small"), size: .sm)
  }
  .padding(Space.screenMargin)
}
