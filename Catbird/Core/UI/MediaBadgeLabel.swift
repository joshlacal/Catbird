//
//  MediaBadgeLabel.swift
//  Catbird
//

import SwiftUI

// MARK: - Media Badge

enum AltTextBadgeMetrics {
  static func side(isLarge: Bool) -> CGFloat { isLarge ? 32 : 24 }
}

/// The small dark capsule drawn over the corner of post media ("ALT", "GIF").
/// Every media badge uses this so they share one size, font and background,
/// and all follow the "Larger alt text badges" accessibility setting.
struct MediaBadgeLabel: View {
  let text: String
  let isLarge: Bool
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Text(text)
      .appFont(isLarge ? AppTextRole.subheadline.weight(.semibold) : AppTextRole.caption2.weight(.semibold))
      .foregroundStyle(theme.onMediaOverlay)
      .frame(minWidth: AltTextBadgeMetrics.side(isLarge: isLarge))
      .padding(.horizontal, isLarge ? Space.sm : Space.xs)
      .padding(.vertical, isLarge ? Space.xs : Space.hairline)
      .background(theme.mediaOverlayScrim, in: Radius.capsule)
  }
}
