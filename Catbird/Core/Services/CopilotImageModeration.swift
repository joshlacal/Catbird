import Foundation
import Observation
import Petrel

/// A live decision for one account, post and sheet context. Never saved in history.
struct CopilotImageModerationSnapshot: Equatable, Sendable {
  let context: CopilotContext
  let accountDID: String
  let accountRevision: UInt64
  let clientID: ObjectIdentifier?
  let policy: ModerationPolicy
  let presentation: PostModerationPresentation
  let rowVisible: Bool
  /// Per-quoted-post moderation presentations keyed by quoted post AT URI.
  /// Quoted post images fail closed if their presentation is missing or moderated.
  let quotedPresentations: [String: PostModerationPresentation]

  init(
    context: CopilotContext,
    accountDID: String,
    accountRevision: UInt64,
    clientID: ObjectIdentifier?,
    policy: ModerationPolicy,
    presentation: PostModerationPresentation,
    rowVisible: Bool,
    quotedPresentations: [String: PostModerationPresentation] = [:]
  ) {
    self.context = context
    self.accountDID = accountDID
    self.accountRevision = accountRevision
    self.clientID = clientID
    self.policy = policy
    self.presentation = presentation
    self.rowVisible = rowVisible
    self.quotedPresentations = quotedPresentations
  }

  var imageUI: ModerationUI { presentation.body.merged(with: presentation.media) }

  func allows(_ reveal: ModerationRevealState) -> Bool {
    rowVisible && !imageUI.noOverride && (!imageUI.blur || reveal.isRevealed(imageUI))
  }

  /// Checks moderation for a specific candidate. Outer-post images follow `allows(_:)`;
  /// quoted-post images also require the quoted post itself to be unfiltered, unblurred,
  /// and unlocked so a clean wrapper post can never leak moderated quoted pixels.
  func allows(candidate: CopilotImageCandidate, reveal: ModerationRevealState) -> Bool {
    guard allows(reveal) else { return false }
    guard candidate.isQuoted else { return true }
    guard let quotedURI = candidate.postURI,
          let quotedPresentation = quotedPresentations[quotedURI] else {
      return false
    }
    let quotedUI = quotedPresentation.body.merged(with: quotedPresentation.media)
    return !quotedPresentation.decision.ui(.contentList).filter
      && !quotedUI.noOverride
      && !quotedUI.blur
  }

  func permittedCandidates(reveal: ModerationRevealState) -> [CopilotImageCandidate] {
    guard allows(reveal) else { return [] }
    return context.imageCandidates.filter { allows(candidate: $0, reveal: reveal) }
  }

  static func make(
    context: CopilotContext, accountDID: String, accountRevision: UInt64,
    clientID: ObjectIdentifier?, post: AppBskyFeedDefs.PostView, policy: ModerationPolicy,
    revealedFilter: String?, listFilterExemptDID: String? = nil
  ) -> Self? {
    guard !accountDID.isEmpty, policy.accountDID == accountDID else { return nil }
    let builtEvidence = CopilotPostEvidenceBuilder.build(post)
    switch context {
    case .post(let uri, let cid, let author, _, let evidence?):
      guard uri == post.uri.uriString(),
            cid == post.cid.string,
            author == post.author.did.didString(),
            evidence == builtEvidence else { return nil }
    case .thread(let anchorURI, let evidence?):
      guard anchorURI == post.uri.uriString(),
            evidence == builtEvidence else { return nil }
    default:
      return nil
    }
    let presentation = PostModerationPresentation.make(
      post: post, policy: policy, surface: .contentList, listFilterExemptDID: listFilterExemptDID)
    let quotedPresentations = collectQuotedPresentations(in: post, policy: policy)
    return Self(
      context: context, accountDID: accountDID, accountRevision: accountRevision,
      clientID: clientID, policy: policy, presentation: presentation,
      rowVisible: !presentation.hidesRow || revealedFilter == presentation.filterIdentity,
      quotedPresentations: quotedPresentations
    )
  }

  private static func collectQuotedPresentations(
    in post: AppBskyFeedDefs.PostView,
    policy: ModerationPolicy
  ) -> [String: PostModerationPresentation] {
    var result: [String: PostModerationPresentation] = [:]
    guard let firstQuoted = PostModerationPresentation.quotedRecord(in: post) else {
      return result
    }
    let firstURI = firstQuoted.uri.uriString()
    result[firstURI] = PostModerationPresentation.make(quoted: firstQuoted, policy: policy)

    // Match CopilotPostEvidenceBuilder.maximumQuotedPosts (depth <= 2).
    if let embeds = firstQuoted.embeds {
      for embed in embeds.prefix(2) {
        let nestedUnion: AppBskyEmbedRecord.ViewRecordUnion?
        switch embed {
        case .appBskyEmbedRecordView(let view):
          nestedUnion = view.record
        case .appBskyEmbedRecordWithMediaView(let view):
          nestedUnion = view.record.record
        default:
          nestedUnion = nil
        }
        if case .appBskyEmbedRecordViewRecord(let nested) = nestedUnion {
          let nestedURI = nested.uri.uriString()
          if result[nestedURI] == nil {
            result[nestedURI] = PostModerationPresentation.make(quoted: nested, policy: policy)
          }
        }
      }
    }
    return result
  }
}

/// The bridge reads observable account/policy/post state each time, never a
/// captured moderation decision. Missing bridges deny images by default.
struct CopilotImageModerationSource: Sendable {
  let read: @MainActor @Sendable (CopilotContext, String) -> CopilotImageModerationSnapshot?

  @MainActor
  func authorization(
    snapshot: CopilotImageModerationSnapshot?, revealSession: CopilotImageRevealSession
  ) -> CopilotImageAuthorization {
    guard let snapshot else { return .denied }
    let reveal = revealSession.reveal(for: snapshot)
    guard snapshot.allows(reveal) else { return .denied }
    let revision = revealSession.revision
    let basePermits: @MainActor @Sendable (CopilotContext, String) -> Bool = { context, accountDID in
      context == snapshot.context && accountDID == snapshot.accountDID
        && revealSession.revision == revision
        && self.read(context, accountDID) == snapshot && snapshot.allows(reveal)
    }
    return CopilotImageAuthorization(
      permits: basePermits,
      permitsCandidate: { context, accountDID, candidateID in
        guard basePermits(context, accountDID) else { return false }
        guard let candidate = context.imageCandidates.first(where: { $0.id == candidateID }) else {
          return false
        }
        return snapshot.allows(candidate: candidate, reveal: reveal)
      }
    )
  }
}

/// A deliberate Hide revokes outstanding grants synchronously, before task
/// cancellation propagates. Reveal permissions never outlive this sheet session.
@MainActor @Observable
final class CopilotImageRevealSession {
  private(set) var revision: UInt64 = 0
  private var snapshot: CopilotImageModerationSnapshot?
  private var state = ModerationRevealState()

  func reveal(for current: CopilotImageModerationSnapshot?) -> ModerationRevealState {
    snapshot == current ? state : ModerationRevealState()
  }

  func show(_ snapshot: CopilotImageModerationSnapshot) {
    guard snapshot.rowVisible, !snapshot.imageUI.noOverride else { return }
    revision &+= 1
    self.snapshot = snapshot
    state.show(snapshot.imageUI)
  }

  func hide() {
    revision &+= 1
    snapshot = nil
    state.hide()
  }
}

/// Rechecked at the pixel boundaries. A prior selection or saved context is
/// never itself authorization to fetch, tokenize or generate with an image.
struct CopilotImageAuthorization: Sendable {
  let permits: @MainActor @Sendable (CopilotContext, String) -> Bool
  let permitsCandidate: @MainActor @Sendable (CopilotContext, String, String) -> Bool

  init(permits: @escaping @MainActor @Sendable (CopilotContext, String) -> Bool) {
    self.permits = permits
    self.permitsCandidate = { context, accountDID, _ in permits(context, accountDID) }
  }

  init(
    permits: @escaping @MainActor @Sendable (CopilotContext, String) -> Bool,
    permitsCandidate: @escaping @MainActor @Sendable (CopilotContext, String, String) -> Bool
  ) {
    self.permits = permits
    self.permitsCandidate = permitsCandidate
  }

  static let denied = Self(
    permits: { _, _ in false },
    permitsCandidate: { _, _, _ in false }
  )

  func require(context: CopilotContext, accountDID: String, candidateIDs: [String] = []) async throws {
    try Task.checkCancellation()
    guard await permits(context, accountDID) else { throw CancellationError() }
    for id in candidateIDs {
      try Task.checkCancellation()
      guard await permitsCandidate(context, accountDID, id) else { throw CancellationError() }
    }
    try Task.checkCancellation()
  }
}
