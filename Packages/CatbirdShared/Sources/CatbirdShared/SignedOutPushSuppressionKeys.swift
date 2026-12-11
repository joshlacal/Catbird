import Foundation

/// Shared App Group `UserDefaults` keys for signed-out push suppression
/// between the main app (`SignedOutPushSuppression`) and `NotificationServiceExtension`.
public enum SignedOutPushSuppressionKeys: Sendable {
  public static let signedOut = "signedOutForPush"
  public static let pushActiveAccountDID = "pushActiveAccountDID"
  public static let sessionEndedAccountDIDs = "sessionEndedPushAccountDIDs"
  public static let sessionEndedAccountLimit = 16
}
