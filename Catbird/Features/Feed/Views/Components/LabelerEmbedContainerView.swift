import Petrel
import SwiftUI

/// Interactive container for an embedded moderation labeler card in a feed post.
/// Keeps like and subscribe actions independently tappable while preserving a
/// VoiceOver container action to open the labeler profile.
struct LabelerEmbedContainerView: View {
  let labeler: AppBskyLabelerDefs.LabelerView
  let isReadOnlyPreview: Bool
  let onOpenProfile: () -> Void

  @Environment(AppState.self) private var appState
  @Environment(\.moderationPolicy) private var moderationPolicy

  @State private var cardState: LabelerEmbedCardState

  init(
    labeler: AppBskyLabelerDefs.LabelerView,
    isReadOnlyPreview: Bool,
    onOpenProfile: @escaping () -> Void
  ) {
    self.labeler = labeler
    self.isReadOnlyPreview = isReadOnlyPreview
    self.onOpenProfile = onOpenProfile
    self._cardState = State(
      initialValue: LabelerEmbedCardState(
        likeRecordURI: labeler.viewer?.like,
        likeCount: labeler.likeCount ?? 0
      )
    )
  }

  private var labelerDID: String { labeler.creator.did.didString() }
  private var canSubscribe: Bool { labelerDID != ModerationPrefs.blueskyModerationDID }

  private var cardIdentity: LabelerEmbedCardIdentity {
    LabelerEmbedCardIdentity(accountDID: appState.userDID, labelerURI: labeler.uri)
  }

  private var cardSnapshot: LabelerEmbedCardSnapshot {
    LabelerEmbedCardSnapshot(
      identity: cardIdentity,
      likeRecordURI: labeler.viewer?.like,
      likeCount: labeler.likeCount ?? 0
    )
  }

  private var isSubscribed: Bool {
    guard moderationPolicy.accountDID == appState.userDID else {
      return !canSubscribe
    }
    return LabelerLabelSettings.isSubscribed(labelerDID, prefs: moderationPolicy.prefs)
  }

  var body: some View {
    let snapshot = cardSnapshot
    LabelerView(
      labeler: labeler,
      isLiked: cardState.isLiked(for: snapshot),
      likeCount: cardState.displayedLikeCount(for: snapshot),
      isLikeBusy: cardState.isLikeBusy(for: snapshot.identity),
      isSubscribed: isSubscribed,
      isSubscriptionBusy: cardState.isSubscriptionBusy(for: snapshot.identity),
      canSubscribe: canSubscribe,
      onLikeTapped: isReadOnlyPreview ? nil : { toggleLike(shouldLike: $0) },
      onSubscribeTapped: isReadOnlyPreview ? nil : { toggleSubscription(shouldSubscribe: $0) }
    )
    .catbirdAccessibleContainerAction(
      String(
        localized: "Open moderation service",
        comment: "VoiceOver action to open an embedded moderation labeler profile."
      ),
      isEnabled: !isReadOnlyPreview,
      action: onOpenProfile
    )
    .onAppear {
      cardState.sync(to: cardSnapshot)
    }
    .onChange(of: cardIdentity) { _, _ in
      cardState.sync(to: cardSnapshot)
    }
  }

  private func toggleLike(shouldLike: Bool) {
    guard let client = appState.atProtoClient else { return }
    let snapshot = cardSnapshot
    let account = snapshot.identity.accountDID
    let subject = ComAtprotoRepoStrongRef(uri: labeler.uri, cid: labeler.cid)

    cardState.toggleLike(
      shouldLike: shouldLike,
      snapshot: snapshot,
      onFailure: { message in
        if appState.userDID == account {
          showFailureToast(message)
        }
      },
      operation: { previousLikeURI in
        let did = try await client.getDid()
        guard appState.userDID == account else { return .stale }
        if shouldLike {
          return try await performLike(client: client, did: did, subject: subject, account: account)
        } else {
          return try await performUnlike(client: client, did: did, existingURI: previousLikeURI, account: account)
        }
      }
    )
  }

  @MainActor
  private func performLike(
    client: ATProtoClient,
    did: String,
    subject: ComAtprotoRepoStrongRef,
    account: String
  ) async throws -> LabelerEmbedLikeOutcome {
    let likeRecord = AppBskyFeedLike(
      subject: subject,
      createdAt: ATProtocolDate(date: Date()),
      via: nil
    )
    let input = ComAtprotoRepoCreateRecord.Input(
      repo: try ATIdentifier(string: did),
      collection: AppBskyFeedLike.typeNSID,
      record: .record(likeRecord)
    )
    let (code, data) = try await client.com.atproto.repo.createRecord(input: input)
    guard appState.userDID == account else { return .stale }
    if (200..<300).contains(code), let uri = data?.uri {
      return .liked(uri)
    }
    return .failed(
      message: String(
        localized: "Couldn’t like this moderation service. Try again.",
        comment: "Error toast when liking a moderation labeler fails."
      )
    )
  }

  @MainActor
  private func performUnlike(
    client: ATProtoClient,
    did: String,
    existingURI: ATProtocolURI?,
    account: String
  ) async throws -> LabelerEmbedLikeOutcome {
    guard let existingURI, let rkey = existingURI.recordKey else {
      return .failed(message: nil)
    }
    let input = ComAtprotoRepoDeleteRecord.Input(
      repo: try ATIdentifier(string: did),
      collection: AppBskyFeedLike.typeNSID,
      rkey: try RecordKey(keyString: rkey)
    )
    let (code, _) = try await client.com.atproto.repo.deleteRecord(input: input)
    guard appState.userDID == account else { return .stale }
    if (200..<300).contains(code) {
      return .unliked
    }
    return .failed(
      message: String(
        localized: "Couldn’t unlike this moderation service. Try again.",
        comment: "Error toast when unliking a moderation labeler fails."
      )
    )
  }

  private func toggleSubscription(shouldSubscribe: Bool) {
    let snapshot = cardSnapshot
    let account = snapshot.identity.accountDID
    let manager = appState.preferencesManager
    let did = labeler.creator.did

    cardState.toggleSubscription(
      canSubscribe: canSubscribe,
      snapshot: snapshot,
      onFailure: { message in
        if appState.userDID == account, manager.accountDID == account {
          showFailureToast(message)
        }
      },
      operation: {
        if !appState.moderationPolicy.isConfirmed || appState.moderationPolicy.accountDID != account {
          _ = try await manager.refreshSettingsPreferences(expectedAccountDID: account)
          guard appState.userDID == account, manager.accountDID == account else { return }
        }
        if shouldSubscribe {
          try await manager.addLabeler(did, expectedAccountDID: account)
        } else {
          try await manager.removeLabeler(did, expectedAccountDID: account)
        }
      }
    )
  }

  private func showFailureToast(_ message: String) {
    appState.toastManager.show(
      ToastItem(
        message: message,
        icon: "exclamationmark.triangle.fill",
        duration: 3.0
      )
    )
  }
}
