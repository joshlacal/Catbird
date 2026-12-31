import Foundation
import Petrel

/// Pure resolution and write helpers for `ModerationCauseDetailsView`.
enum ModerationCausePreferenceActions {
  /// Returns the active preference the moderation engine applies to `cause`:
  /// the issuing labeler's stored choice when present (for both custom and
  /// built-in labels, matching `ModerationDecision.addLabel`), then the global
  /// preference, then the cause's evaluated setting.
  static func resolvedSetting(
    for cause: ModerationCause,
    policy: ModerationPolicy,
    accountDID: String
  ) -> LabelPreference {
    guard policy.isConfirmed, policy.accountDID == accountDID else {
      return cause.setting
    }
    let identifier = cause.definition.identifier
    if case .labeler(let did) = cause.source {
      if let scoped = policy.prefs.labelers.first(where: { $0.did == did })?.labels[identifier] {
        return scoped
      }
    }
    return policy.prefs.labels[identifier] ?? cause.setting
  }

  /// Builds the preference writes for changing `cause` to `preference`.
  ///
  /// - Labels defined by a labeler (`definition.definedBy != nil`) always save
  ///   to that labeler via `LabelerLabelSettings.serviceWrite`.
  /// - Built-in labels issued by a labeler that already has a stored choice for
  ///   the label save back to that labeler via `LabelerLabelSettings.serviceWrite`.
  /// - Otherwise, global writes save the canonical key and its legacy alias
  ///   together via `ContentFilterSettings.globalWrites`.
  static func writes(
    for cause: ModerationCause,
    preference: LabelPreference,
    policy: ModerationPolicy,
    accountDID: String
  ) -> [ContentLabelPreference] {
    let identifier = cause.definition.identifier
    if let labelerDIDString = targetLabelerDID(for: cause, policy: policy, accountDID: accountDID) {
      guard let labelerDID = try? DID(didString: labelerDIDString) else { return [] }
      return [
        LabelerLabelSettings.serviceWrite(
          identifier: identifier,
          preference: preference,
          labelerDID: labelerDID
        )
      ]
    }
    let canonical = ModerationPrefs.canonicalLabelIdentifier(identifier)
    return ContentFilterSettings.globalWrites(identifier: canonical, preference: preference)
  }

  private static func targetLabelerDID(
    for cause: ModerationCause,
    policy: ModerationPolicy,
    accountDID: String
  ) -> String? {
    if let definedBy = cause.definition.definedBy {
      return definedBy
    }
    guard policy.isConfirmed,
      policy.accountDID == accountDID,
      case .labeler(let did) = cause.source,
      policy.prefs.labelers.first(where: { $0.did == did })?.labels[cause.definition.identifier] != nil
    else {
      return nil
    }
    return did
  }
}
