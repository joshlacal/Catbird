import CatbirdShared
import Petrel

extension AppState {
  /// Returns subscribed labeler DIDs plus Catbird Anti-Spam when enabled in `atproto-accept-labelers`.
  @MainActor
  func effectiveModerationLabelerDIDs(from subscriptions: [LabelerPreference]) -> [String] {
    var labelerDIDs = subscriptions.map { $0.did.didString() }
    if preferencesManager.includeCatbirdSpamLabelerInHeader,
      !labelerDIDs.contains(AutomatedFunnelLabelPolicy.primaryLabelerDID)
    {
      labelerDIDs.append(AutomatedFunnelLabelPolicy.primaryLabelerDID)
    }
    return labelerDIDs
  }

  // periphery:ignore - Used by ModerationServicesHubLifecycleTests.
  @MainActor
  func installNotificationManagerForTesting(_ manager: NotificationManager) {
    notificationManager = manager
    notificationManager.configure(with: self)
  }
}
