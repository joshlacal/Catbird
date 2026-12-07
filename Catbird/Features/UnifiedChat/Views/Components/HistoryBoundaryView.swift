import SwiftUI

/// Tappable inline pill indicating the user's MLS history boundary.
/// Explains why earlier messages aren't decryptable and offers a backup-restore
/// shortcut when encrypted chat backups are available.
@available(iOS 16.0, macOS 13.0, *)
struct HistoryBoundaryView: View {
  @Environment(\.catbirdTheme) private var theme
  let text: String
  var onRestoreFromBackup: (() -> Void)? = nil

  @State private var showingExplanation = false

  var body: some View {
    Button {
      showingExplanation = true
    } label: {
      HStack(spacing: Space.xs) {
        Image(systemName: "lock.fill")
          .appFont(AppTextRole.caption2)
        Text(text)
          .appFont(AppTextRole.footnote)
        Image(systemName: "info.circle")
          .appFont(AppTextRole.caption2)
      }
      .foregroundStyle(theme.text(.secondary))
    }
    .buttonStyle(.catbird(.muted, size: .sm))
    .frame(maxWidth: .infinity)
    .padding(.vertical, Space.sm)
    .accessibilityHint(
      Text("Learn why earlier encrypted messages aren’t visible", comment: "Accessibility hint for encrypted chat history boundary pill")
    )
    .alert(
      Text("Earlier Messages Unavailable", comment: "Alert title explaining encrypted chat history boundary"),
      isPresented: $showingExplanation
    ) {
      if let onRestoreFromBackup {
        Button("Restore from Backup") {
          onRestoreFromBackup()
        }
      }
      Button("Done", role: .cancel) {}
    } message: {
      if onRestoreFromBackup != nil {
        Text("End-to-end encryption protects messages sent before you joined or linked this device. If you have an encrypted backup, you can restore earlier history.")
      } else {
        Text("End-to-end encryption protects messages sent before you joined or linked this device.")
      }
    }
  }
}
