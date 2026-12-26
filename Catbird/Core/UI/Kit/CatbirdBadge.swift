//
//  CatbirdBadge.swift
//  Catbird
//
//  Tiny non-interactive capsule label backed by `CatbirdTone` and `@Environment(\.catbirdTheme)`.
//  Text badge or icon-only badge (which requires an accessibility label), never empty.
//

import SwiftUI

struct CatbirdBadge: View {
  private let text: Text?
  private let systemImage: String?
  private let accessibilityText: Text?
  private let wraps: Bool
  var tone: CatbirdTone

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.colorSchemeContrast) private var contrast

  private var increased: Bool { theme.isHighContrast || contrast == .increased }

  /// - Parameter wraps: For words that can be too long for one line at the largest text sizes.
  init(
    _ text: LocalizedStringKey, systemImage: String? = nil, tone: CatbirdTone = .neutral, wraps: Bool = false
  ) {
    self.init(Text(text), systemImage: systemImage, tone: tone, wraps: wraps)
  }

  init(_ text: Text, systemImage: String? = nil, tone: CatbirdTone = .neutral, wraps: Bool = false) {
    self.text = text
    self.systemImage = systemImage
    self.accessibilityText = nil
    self.wraps = wraps
    self.tone = tone
  }

  /// Icon-only badge.
  init(
    systemImage: String, accessibilityLabel: LocalizedStringKey, tone: CatbirdTone = .neutral
  ) {
    self.text = nil
    self.systemImage = systemImage
    self.accessibilityText = Text(accessibilityLabel)
    self.wraps = false
    self.tone = tone
  }

  /// The icon and the fill carry the tone. Small words in a status color are hard to read on their own tint.
  private var wordColor: Color {
    switch tone {
    case .neutral: theme.text(.secondary)
    case .info, .accent: theme.accentText
    case .success, .warning, .danger: theme.text(.primary)
    }
  }

  /// The round ends of a capsule would cut into words on several lines. On one line both look the same.
  @ViewBuilder private func plate(_ color: Color) -> some View {
    if wraps {
      plate(color, in: Radius.lg.shape)
    } else {
      plate(color, in: Radius.capsule)
    }
  }

  private func plate(_ color: Color, in shape: some InsettableShape) -> some View {
    shape
      .fill(color.opacity(increased ? 0.22 : 0.14))
      .overlay {
        if increased {
          shape.strokeBorder(color.opacity(0.4), lineWidth: 1)
        }
      }
  }

  var body: some View {
    let toneColor = tone.color(in: theme)
    HStack(spacing: Space.xs) {
      if let systemImage {
        Image(systemName: systemImage)
          .foregroundStyle(toneColor)
          .accessibilityHidden(text != nil)
      }
      if let text {
        text
          .lineLimit(wraps ? nil : 1)
          .fixedSize(horizontal: false, vertical: wraps)
          .foregroundStyle(wordColor)
      }
    }
    .appFont(AppTextRole.caption2.weight(.semibold))
    .padding(.horizontal, Space.sm)
    .padding(.vertical, Space.xs)
    .background { plate(toneColor) }
    .modifier(BadgeAccessibility(label: accessibilityText))
  }
}

private struct BadgeAccessibility: ViewModifier {
  let label: Text?

  @ViewBuilder func body(content: Content) -> some View {
    if let label {
      content.accessibilityElement(children: .ignore).accessibilityLabel(label)
    } else {
      content
    }
  }
}

#Preview("Badges") {
  HStack {
    CatbirdBadge(Text(verbatim: "New"), tone: .accent)
    CatbirdBadge(Text(verbatim: "Muted"), systemImage: "speaker.slash")
    CatbirdBadge(Text(verbatim: "Verified"), systemImage: "checkmark", tone: .success)
    CatbirdBadge(Text(verbatim: "Beta"), tone: .warning)
    CatbirdBadge(Text(verbatim: "Blocked"), tone: .danger)
  }
  .padding(Space.screenMargin)
}
