import SwiftUI

/// Shows only when saved settings can't be loaded or a change failed to save. While settings are
/// ready or saving, it renders nothing.
struct SettingsPersistenceStatusSection: View {
  let settings: AppSettings

  /// The scroll ID of the section's first row, for a screen that scrolls back to its top.
  static let firstRowID = "SettingsPersistenceStatus"

  /// Whether the section shows for `settings`, at the top of its screen.
  static func isShown(for settings: AppSettings) -> Bool {
    switch settings.persistenceState {
    case .unavailable, .saveFailed: true
    case .ready, .saving: false
    }
  }

  var body: some View {
    switch settings.persistenceState {
    case .unavailable:
      Section {
        CatbirdNotice(
          tone: .warning,
          title: "Settings couldn’t load",
          message: "Catbird can’t read your saved settings right now. Try again to load them. The rest of the app still works.")
          .accessibilityIdentifier("SettingsPersistenceStatus")
          .id(Self.firstRowID)
        Button("Try Again") {
          settings.retryPersistence()
        }
        .accessibilityIdentifier("SettingsPersistenceRetry")
      }
    case .saveFailed:
      Section {
        CatbirdNotice(
          tone: .danger,
          title: "Changes weren’t saved",
          message: "Catbird is still using your previous settings. Try again to save the changes below.")
          .accessibilityIdentifier("SettingsPersistenceStatus")
          .id(Self.firstRowID)
        Text(settings.pendingChangesDescription)
          .accessibilityIdentifier("SettingsPersistencePendingChanges")
        Button("Try Again") {
          settings.retryPersistence()
        }
        .accessibilityIdentifier("SettingsPersistenceRetry")
      } footer: {
        Text("Save these changes before you switch accounts or close Catbird.")
      }
    case .ready, .saving:
      EmptyView()
    }
  }
}
