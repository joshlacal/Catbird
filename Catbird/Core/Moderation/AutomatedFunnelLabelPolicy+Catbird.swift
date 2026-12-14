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

    for labeler in policy.prefs.labelers {
      subscribed.insert(labeler.did)
      if let pref = labeler.labels[AutomatedFunnelLabelPolicy.labelValue] {
        if pref == .ignore {
          ignored.insert(labeler.did)
        } else {
          enabled.insert(labeler.did)
        }
      }
    }

    self.init(
      subscribedLabelerDIDs: subscribed,
      ignoredLabelerDIDs: ignored,
      globallyIgnored: policy.prefs.labels[AutomatedFunnelLabelPolicy.labelValue] == .ignore,
      explicitlyEnabledLabelerDIDs: enabled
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

  /// Evaluates whether a thread reply post should be sunk below normal human replies.
  static func shouldSinkThreadReply(
    post: AppBskyFeedDefs.PostView,
    policy: ModerationPolicy? = nil,
    viewerDID: String? = nil,
    now: Date = Date()
  ) -> Bool {
    let authorLabels = post.author.labels ?? []
    let postLabels = post.labels ?? []
    guard !authorLabels.isEmpty || !postLabels.isEmpty else { return false }

    return shouldSinkThreadReply(
      authorDID: post.author.did.didString(),
      authorLabels: authorLabels.map(AutomatedFunnelLabelRecord.init),
      postLabels: postLabels.map(AutomatedFunnelLabelRecord.init),
      viewerDID: viewerDID ?? policy?.accountDID,
      isAuthorFollowedByViewer: post.author.viewer?.following != nil,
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
