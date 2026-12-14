import CatbirdShared
import Foundation
import Petrel

public enum AutomatedAccountFilter: String, Codable, CaseIterable, Sendable {
  case off
  case notFollowing
  case all

  var localizedTitle: String {
    switch self {
    case .off: String(localized: "Off")
    case .notFollowing: String(localized: "Accounts I don’t follow")
    case .all: String(localized: "All automated accounts")
    }
  }
}

/// Nest extends the notification preferences object, not the Bluesky Lexicon.
/// Omitted keys must not reset another device's settings or grant push consent.
struct NotificationPreferencePatch: Encodable, Sendable {
  let categories: AppBskyNotificationPutPreferencesV2.Input
  let filterAutomatedAccounts: AutomatedAccountFilter?
  let filterSuspectedSpam: Bool?

  init(_ requested: NotificationPreferences, changedFrom prior: NotificationPreferences) {
    categories = requested.toPutPreferencesInput(changedFrom: prior)
    filterAutomatedAccounts =
      requested.filterAutomatedAccounts == prior.filterAutomatedAccounts ? nil : requested.filterAutomatedAccounts
    filterSuspectedSpam =
      requested.filterSuspectedSpam == prior.filterSuspectedSpam ? nil : requested.filterSuspectedSpam
  }

  private enum CodingKeys: CodingKey {
    case filterAutomatedAccounts, filterSuspectedSpam
  }

  func encode(to encoder: Encoder) throws {
    try categories.encode(to: encoder)
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encodeIfPresent(filterAutomatedAccounts, forKey: .filterAutomatedAccounts)
    try container.encodeIfPresent(filterSuspectedSpam, forKey: .filterSuspectedSpam)
  }

  var isEmptyNotificationUpdate: Bool {
    categories.isEmptyNotificationUpdate && filterAutomatedAccounts == nil && filterSuspectedSpam == nil
  }

  var notificationChangesDescription: String {
    var changes = [categories.notificationChangesDescription]
    if let filterAutomatedAccounts {
      changes.append(String(localized: "Filter automated accounts: \(filterAutomatedAccounts.localizedTitle)"))
    }
    if let filterSuspectedSpam {
      changes.append(
        filterSuspectedSpam
          ? String(localized: "Filter suspected spam: On") : String(localized: "Filter suspected spam: Off"))
    }
    return changes.filter { !$0.isEmpty }.joined(separator: "\n")
  }

  func isConfirmed(by snapshot: AppBskyNotificationDefs.Preferences) -> Bool {
    if let filterAutomatedAccounts,
      snapshot.extraFields["filterAutomatedAccounts"] != .string(filterAutomatedAccounts.rawValue)
    {
      return false
    }
    if let filterSuspectedSpam, snapshot.extraFields["filterSuspectedSpam"] != .bool(filterSuspectedSpam) {
      return false
    }
    return true
  }
}

extension NotificationPreferencesService {
  /// Request live behavioral labels on notification pages only. Never displace a subscribed
  /// labeler or weaken Bluesky's redaction when adding Catbird's labeler.
  static func listSocialNotifications(
    _ client: ATProtoClient, input: AppBskyNotificationListNotifications.Parameters
  ) async throws -> (responseCode: Int, data: AppBskyNotificationListNotifications.Output?) {
    let configured = await client.configuredLabelers()
    let labelers = notificationLabelers(configured)
    return try await NetworkService.withCallOptions(.init(acceptLabelers: labelers)) {
      try await client.app.bsky.notification.listNotifications(input: input)
    }
  }

  static func notificationLabelers(_ configured: [AcceptedLabeler]?) -> [XRPCLabeler] {
    var labelers =
      configured?.map { XRPCLabeler(did: $0.did.didString(), redact: $0.redact) }
      ?? [XRPCLabeler(did: ModerationPrefs.blueskyModerationDID, redact: true)]
    let intel = AutomatedFunnelLabelPolicy.primaryLabelerDID
    if labelers.count < 20 && !labelers.contains(where: { $0.did == intel }) {
      labelers.append(XRPCLabeler(did: intel))
    }
    return labelers
  }
}
