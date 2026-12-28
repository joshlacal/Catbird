//
//  PostViaBadgeView.swift
//  Catbird
//
//  Displays the client `via <client>` tag alongside the thread detail timestamp
//  row when ATProto Developer Mode is enabled.
//

import SwiftUI

struct PostViaBadgeView: View {
  let clientName: String
  var onInspect: (() -> Void)?

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    if let onInspect {
      Button {
        PlatformHaptics.selection()
        onInspect()
      } label: {
        labelContent
          .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget, alignment: .leading)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(
        String(
          localized: "Posted via \(clientName), inspect ATProto record",
          comment: "VoiceOver label for the client via tag button in thread detail."
        )
      )
      .accessibilityIdentifier("threadMainPost.viaBadge")
    } else {
      labelContent
        .accessibilityLabel(
          String(
            localized: "Posted via \(clientName)",
            comment: "VoiceOver label for the client via tag in thread detail."
          )
        )
        .accessibilityIdentifier("threadMainPost.viaBadge")
    }
  }

  private var labelContent: some View {
    HStack(spacing: Space.xs) {
      Text(verbatim: "·")
        .appFont(AppTextRole.footnote)
        .foregroundStyle(theme.text(.tertiary))
        .accessibilityHidden(true)
      Text(
        "via \(clientName)",
        comment: "Developer metadata showing which client created a post — variable is the client name."
      )
      .appFont(AppTextRole.footnote.monospaced())
      .foregroundStyle(theme.text(.secondary))
      .lineLimit(1)
    }
  }
}
