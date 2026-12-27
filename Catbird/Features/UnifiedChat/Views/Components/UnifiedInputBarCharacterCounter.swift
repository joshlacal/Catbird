import SwiftUI

/// Right-aligned monospaced-digit grapheme counter displayed below the input row
/// when approaching or exceeding the active character limit.
struct UnifiedInputBarCharacterCounter: View {
  let length: Int
  let limit: Int
  let isOverLimit: Bool

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    HStack {
      Spacer(minLength: 0)
      Text(verbatim: "\(length.formatted())/\(limit.formatted())")
        .appFont(AppTextRole.caption.monospacedDigits())
        .foregroundStyle(isOverLimit ? theme.semantic(.danger) : theme.text(.secondary))
        .accessibilityLabel(
          isOverLimit
            ? String(
              localized: "Message too long. \(length) of \(limit) characters.",
              comment: "VoiceOver: message exceeds limit (%1$lld = length, %2$lld = limit)"
            )
            : String(
              localized: "\(length) of \(limit) characters",
              comment: "VoiceOver: character count in composer (%1$lld = length, %2$lld = limit)"
            )
        )
        .accessibilityIdentifier("unifiedInputBarCharacterCounter")
    }
    .padding(.horizontal, Space.sm)
  }
}
