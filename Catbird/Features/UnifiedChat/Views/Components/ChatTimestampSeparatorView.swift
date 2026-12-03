import SwiftUI

/// The centred timestamp between messages, shown when the day changes or after
/// a gap of 15 minutes or more ("Today 4:26 PM").
struct ChatTimestampSeparatorView: View {
  let date: Date

  @Environment(\.catbirdTheme) private var catbirdTheme

  var body: some View {
    Text(verbatim: ChatTimestampFormatter.label(for: date))
      .appFont(AppTextRole.caption.weight(.medium))
      .foregroundStyle(catbirdTheme.text(.secondary))
      .multilineTextAlignment(.center)
      .frame(maxWidth: .infinity)
      .padding(.top, Space.md)
      .padding(.bottom, Space.xs)
      .padding(.horizontal, Space.screenMargin)
      .accessibilityAddTraits(.isHeader)
  }
}
