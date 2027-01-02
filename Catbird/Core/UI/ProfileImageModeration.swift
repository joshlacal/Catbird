import Foundation
import Petrel

// Moderation of profile images (avatars and banners) and of the pictures of
// feeds and lists through the label engine.
// An image the engine blurs is never loaded: callers draw a neutral placeholder
// instead, and do not open the full-size viewer for it.

/// The account an avatar or banner belongs to, as the moderation engine sees it.
///
/// Callers pass the account DID when they have it. Without one, the DID is read
/// from the labels: an account label's URI is the DID and a profile-record
/// label's URI names it, so the account's own self-labels still count.
struct ProfileImageModerationSubject: Sendable {
  let moderationDID: String
  let moderationLabels: [ComAtprotoLabelDefs.Label]?

  init(did: String?, labels: [ComAtprotoLabelDefs.Label]?) {
    moderationLabels = labels
    if let did, !did.isEmpty {
      moderationDID = did
    } else {
      moderationDID = labels?.lazy.compactMap(Self.subjectDID(of:)).first ?? ""
    }
  }

  /// The account DID that a label on an account or on its profile record is
  /// about, or `nil` for a label on anything else.
  static func subjectDID(of label: ComAtprotoLabelDefs.Label) -> String? {
    let uri = label.uri.uriString()
    if uri.hasPrefix("did:") { return uri }

    let scheme = "at://"
    let suffix = "/app.bsky.actor.profile/self"
    guard uri.hasPrefix(scheme), uri.hasSuffix(suffix), uri.count > scheme.count + suffix.count else { return nil }
    let authority = uri.dropFirst(scheme.count).dropLast(suffix.count)
    return authority.hasPrefix("did:") ? String(authority) : nil
  }
}

private struct ProfileImageSubjectAdapter: ModerationSubjectProfile {
  let did: DID
  let labels: [ComAtprotoLabelDefs.Label]?
  var viewer: AppBskyActorDefs.ViewerState? { nil }
  var moderationStatus: AppBskyActorDefs.StatusView? { nil }
}

extension ModerationPolicy {
  /// Decides a lightweight profile-image subject (which may lack a valid DID).
  func decide(profile subject: ProfileImageModerationSubject) -> ModerationDecision {
    if let did = try? DID(didString: subject.moderationDID) {
      return decide(profile: ProfileImageSubjectAdapter(did: did, labels: subject.moderationLabels))
    }
    let opts = options()
    var decision = ModerationDecision(did: nil)
    for label in subject.moderationLabels ?? [] {
      let target: LabelTarget =
        label.uri.uriString().hasSuffix("/app.bsky.actor.profile/self")
        ? .profile
        : .account
      decision.addLabel(target, label, options: opts)
    }
    return decision
  }

  /// Whether an account's avatar must stay a placeholder: the engine blurs it in
  /// the `avatar` context (account labels and profile-record labels merged).
  func concealsAvatar(did: String?, labels: [ComAtprotoLabelDefs.Label]?) -> Bool {
    profileImageUI(.avatar, did: did, labels: labels).blur
  }

  /// Whether an account's banner must stay a placeholder (`banner` context).
  func concealsBanner(did: String?, labels: [ComAtprotoLabelDefs.Label]?) -> Bool {
    profileImageUI(.banner, did: did, labels: labels).blur
  }

  /// Whether the picture of a feed or list must stay a placeholder. Its creator chose it, so it is
  /// concealed with the feed or list, with media, and with the creator's own avatar.
  func concealsArtwork(labels: [ComAtprotoLabelDefs.Label]?, creator: some ModerationSubjectProfile) -> Bool {
    guard labels?.isEmpty == false || creator.labels?.isEmpty == false else { return false }
    let opts = options()
    var decision = ModerationDecision(did: creator.did)
    if let userDid = opts.userDid, creator.did == userDid {
      decision.isMe = true
    }
    for label in labels ?? [] {
      decision.addLabel(.content, label, options: opts)
    }
    let merged = ModerationDecision.merge(decision, decide(profile: creator))
    let contexts: [ModerationContext] = [.contentList, .contentMedia, .avatar]
    return contexts.contains { merged.ui($0).blur }
  }

  /// The engine's UI result for one profile-image context. An account without
  /// labels skips the engine entirely.
  func profileImageUI(
    _ context: ModerationContext,
    did: String?,
    labels: [ComAtprotoLabelDefs.Label]?
  ) -> ModerationUI {
    guard let labels, !labels.isEmpty else { return .empty }
    return decide(profile: ProfileImageModerationSubject(did: did, labels: labels)).ui(context)
  }
}
