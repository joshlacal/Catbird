import Foundation
import Petrel

extension ModerationCause {
  var labelCause: LabelCause? {
    if case .label(let info) = kind { return info }
    return nil
  }

  var isConfigurableLabelCause: Bool {
    guard let info = labelCause else { return false }
    return !info.noOverride && info.labelDef.configurable
  }
}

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
    guard let info = cause.labelCause else { return .ignore }
    guard policy.isConfirmed, policy.accountDID == accountDID else {
      return info.setting
    }
    let identifier = info.labelDef.identifier
    if case .labeler(let did) = cause.source {
      if let scoped = policy.prefs.labelers.first(where: { $0.did == did })?.labels[identifier] {
        return scoped
      }
    }
    return policy.prefs.labels[identifier] ?? info.setting
  }

  /// Builds the preference writes for changing `cause` to `preference`.
  ///
  /// - Labels defined by a labeler (`labelDef.definedBy != nil`) always save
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
    guard let info = cause.labelCause else { return [] }
    let identifier = info.labelDef.identifier
    if let labelerDID = targetLabelerDID(for: cause, info: info, policy: policy, accountDID: accountDID) {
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
    info: ModerationCause.LabelCause,
    policy: ModerationPolicy,
    accountDID: String
  ) -> DID? {
    if let definedBy = info.labelDef.definedBy {
      return definedBy
    }
    guard policy.isConfirmed,
      policy.accountDID == accountDID,
      case .labeler(let did) = cause.source,
      policy.prefs.labelers.first(where: { $0.did == did })?.labels[info.labelDef.identifier] != nil
    else {
      return nil
    }
    return did
  }
}
