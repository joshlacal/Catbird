import SwiftUI

/// Shown where a device or passkey is added. That moves the account's key
/// epoch, and a story opens only under the newest one.
struct CircleStoryDeviceChangeNotice: View {
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Text(
      "Circle stories you posted in the last day stop opening for everyone after you add a passkey or restore on another device.",
      comment: "Warning shown before adding a recovery passkey or restoring the backup on a device."
    )
    .appFont(AppTextRole.footnote)
    .foregroundStyle(theme.text(.secondary))
    .fixedSize(horizontal: false, vertical: true)
  }
}
