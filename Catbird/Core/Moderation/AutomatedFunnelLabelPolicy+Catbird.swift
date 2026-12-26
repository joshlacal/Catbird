import CatbirdShared
import Foundation
import Petrel

extension AutomatedFunnelLabelRecord {
  init(_ label: ComAtprotoLabelDefs.Label) {
    self.init(
      src: label.src.didString(),
      uri: label.uri.uriString(),
      val: label.val,
      neg: label.neg == true,
      exp: label.exp?.date
    )
  }
}

extension AutomatedFunnelEvaluationContext {
  init(policy: ModerationPolicy?) {
    guard let policy else {
      self = .default
      return
    }

    var subscribed = Set<String>()
    var ignored = Set<String>()
    var enabled = Set<String>()
    var ignoredByLabeler: [String: Set<String>] = [:]
    var enabledByLabeler: [String: Set<String>] = [:]

    for labeler in policy.prefs.labelers {
      let labelerDID = labeler.did.didString()
      subscribed.insert(labelerDID)
      if let pref = labeler.labels[AutomatedFunnelLabelPolicy.labelValue] {
        if pref == .ignore {
          ignored.insert(labelerDID)
        } else {
          enabled.insert(labelerDID)
        }
      }
      for value in AutomatedFunnelLabelPolicy.allCatbirdSpamLabelValues {
        guard let pref = labeler.labels[value] else { continue }
        if pref == .ignore {
          ignoredByLabeler[labelerDID, default: []].insert(value)
        } else {
          enabledByLabeler[labelerDID, default: []].insert(value)
        }
      }
    }

    let globallyIgnoredLabels = Set(
      AutomatedFunnelLabelPolicy.allCatbirdSpamLabelValues.filter {
        policy.prefs.labels[$0] == .ignore
      }
    )

    self.init(
      subscribedLabelerDIDs: subscribed,
      ignoredLabelerDIDs: ignored,
      globallyIgnored: policy.prefs.labels[AutomatedFunnelLabelPolicy.labelValue] == .ignore,
      explicitlyEnabledLabelerDIDs: enabled,
      ignoredLabelsByLabeler: ignoredByLabeler,
      globallyIgnoredLabels: globallyIgnoredLabels,
      explicitlyEnabledLabelsByLabeler: enabledByLabeler
    )
  }
}

extension AutomatedFunnelLabelPolicy {
  /// Evaluates Petrel `ComAtprotoLabelDefs.Label` records against `ModerationPolicy`.
  static func hasActiveLabel(
    in labels: [ComAtprotoLabelDefs.Label]?,
    policy: ModerationPolicy? = nil,
    now: Date = Date()
  ) -> Bool {
    guard let labels, !labels.isEmpty else { return false }
    return hasActiveLabel(
      in: labels.map(AutomatedFunnelLabelRecord.init),
      context: AutomatedFunnelEvaluationContext(policy: policy),
      now: now
    )
  }

  /// Returns active thread-sinkable Catbird spam label values for a reply post
  /// (never includes `follow-spam`).
  static func activeThreadSpamLabels(
    post: AppBskyFeedDefs.PostView,
    policy: ModerationPolicy? = nil,
    viewerDID: String? = nil,
    now: Date = Date()
  ) -> [String] {
    let authorLabels = post.author.labels ?? []
    let postLabels = post.labels ?? []
    guard !authorLabels.isEmpty || !postLabels.isEmpty else { return [] }

    return activeThreadSpamLabels(
      authorDID: post.author.did.didString(),
      authorLabels: authorLabels.map(AutomatedFunnelLabelRecord.init),
      postLabels: postLabels.map(AutomatedFunnelLabelRecord.init),
      viewerDID: viewerDID ?? policy?.accountDID,
      isAuthorFollowedByViewer: post.author.viewer?.following != nil,
      context: AutomatedFunnelEvaluationContext(policy: policy),
      now: now
    )
  }

  /// Evaluates whether a thread reply post should be sunk below normal human replies.
  static func shouldSinkThreadReply(
    post: AppBskyFeedDefs.PostView,
    policy: ModerationPolicy? = nil,
    viewerDID: String? = nil,
    now: Date = Date()
  ) -> Bool {
    !activeThreadSpamLabels(post: post, policy: policy, viewerDID: viewerDID, now: now).isEmpty
  }

  /// Returns active Catbird spam label values that should drive a non-destructive profile callout.
  static func activeProfileCalloutSpamLabels(
    profile: AppBskyActorDefs.ProfileViewDetailed,
    policy: ModerationPolicy? = nil,
    viewerDID: String? = nil,
    isCurrentUser: Bool = false,
    isFollowedByViewer: Bool? = nil,
    now: Date = Date()
  ) -> [String] {
    guard let labels = profile.labels, !labels.isEmpty else { return [] }

    return activeProfileCalloutSpamLabels(
      profileDID: profile.did.didString(),
      labels: labels.map(AutomatedFunnelLabelRecord.init),
      viewerDID: viewerDID ?? policy?.accountDID,
      isCurrentUser: isCurrentUser,
      isFollowedByViewer: isFollowedByViewer ?? (profile.viewer?.following != nil),
      context: AutomatedFunnelEvaluationContext(policy: policy),
      now: now
    )
  }

  /// Evaluates whether a profile header should show the inline bio context callout.
  static func shouldShowProfileBioCallout(
    profile: AppBskyActorDefs.ProfileViewDetailed,
    policy: ModerationPolicy? = nil,
    viewerDID: String? = nil,
    isCurrentUser: Bool = false,
    isFollowedByViewer: Bool? = nil,
    now: Date = Date()
  ) -> Bool {
    guard let labels = profile.labels, !labels.isEmpty else { return false }

    return shouldShowProfileBioCallout(
      profileDID: profile.did.didString(),
      labels: labels.map(AutomatedFunnelLabelRecord.init),
      viewerDID: viewerDID ?? policy?.accountDID,
      isCurrentUser: isCurrentUser,
      isFollowedByViewer: isFollowedByViewer ?? (profile.viewer?.following != nil),
      context: AutomatedFunnelEvaluationContext(policy: policy),
      now: now
    )
  }
}
