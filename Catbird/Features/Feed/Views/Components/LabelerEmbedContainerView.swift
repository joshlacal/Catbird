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

  @State private var likeRecordURI: ATProtocolURI?
  @State private var likeCount: Int
  @State private var isLikeBusy = false
  @State private var isSubscriptionBusy = false

  init(
    labeler: AppBskyLabelerDefs.LabelerView,
    isReadOnlyPreview: Bool,
    onOpenProfile: @escaping () -> Void
  ) {
    self.labeler = labeler
    self.isReadOnlyPreview = isReadOnlyPreview
    self.onOpenProfile = onOpenProfile
    self._likeRecordURI = State(initialValue: labeler.viewer?.like)
    self._likeCount = State(initialValue: labeler.likeCount ?? 0)
  }

  private var labelerDID: String { labeler.creator.did.didString() }
  private var canSubscribe: Bool { labelerDID != ModerationPrefs.blueskyModerationDID }

  private var isSubscribed: Bool {
    guard moderationPolicy.accountDID == appState.userDID else {
      return !canSubscribe
    }
    return LabelerLabelSettings.isSubscribed(labelerDID, prefs: moderationPolicy.prefs)
  }

  var body: some View {
    LabelerView(
      labeler: labeler,
      isLiked: likeRecordURI != nil,
      likeCount: likeCount,
      isLikeBusy: isLikeBusy,
      isSubscribed: isSubscribed,
      isSubscriptionBusy: isSubscriptionBusy,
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
    .onChange(of: labeler.uri) { _, _ in
      likeRecordURI = labeler.viewer?.like
      likeCount = labeler.likeCount ?? 0
    }
  }

  private func toggleLike(shouldLike: Bool) {
    guard !isLikeBusy, let client = appState.atProtoClient else { return }
    let account = appState.userDID
    let previousLikeURI = likeRecordURI
    let previousCount = likeCount
    guard shouldLike ? previousLikeURI == nil : previousLikeURI != nil else { return }

    likeCount = shouldLike ? previousCount + 1 : max(0, previousCount - 1)
    isLikeBusy = true

    Task { @MainActor in
      defer {
        if appState.userDID == account {
          isLikeBusy = false
        }
      }
      do {
        let did = try await client.getDid()
        guard appState.userDID == account else { return }
        if shouldLike {
          try await performLike(
            client: client, did: did, account: account,
            previousLikeURI: previousLikeURI, previousCount: previousCount
          )
        } else {
          try await performUnlike(
            client: client, did: did, account: account,
            previousLikeURI: previousLikeURI, previousCount: previousCount
          )
        }
      } catch {
        guard appState.userDID == account else { return }
        rollbackLike(
          uri: previousLikeURI,
          count: previousCount,
          message: String(
            localized: "Couldn’t update your like. Try again.",
            comment: "Error toast when updating a moderation labeler like fails."
          )
        )
      }
    }
  }

  @MainActor
  private func performLike(
    client: ATProtoClient,
    did: String,
    account: String,
    previousLikeURI: ATProtocolURI?,
    previousCount: Int
  ) async throws {
    let likeRecord = AppBskyFeedLike(
      subject: ComAtprotoRepoStrongRef(uri: labeler.uri, cid: labeler.cid),
      createdAt: ATProtocolDate(date: Date()),
      via: nil
    )
    let input = ComAtprotoRepoCreateRecord.Input(
      repo: try ATIdentifier(string: did),
      collection: AppBskyFeedLike.typeNSID,
      record: .record(likeRecord)
    )
    let (code, data) = try await client.com.atproto.repo.createRecord(input: input)
    guard appState.userDID == account else { return }
    if (200..<300).contains(code), let uri = data?.uri {
      likeRecordURI = uri
    } else {
      rollbackLike(
        uri: previousLikeURI,
        count: previousCount,
        message: String(
          localized: "Couldn’t like this moderation service. Try again.",
          comment: "Error toast when liking a moderation labeler fails."
        )
      )
    }
  }

  @MainActor
  private func performUnlike(
    client: ATProtoClient,
    did: String,
    account: String,
    previousLikeURI: ATProtocolURI?,
    previousCount: Int
  ) async throws {
    guard let existingURI = previousLikeURI, let rkey = existingURI.recordKey else {
      rollbackLike(uri: previousLikeURI, count: previousCount)
      return
    }
    let input = ComAtprotoRepoDeleteRecord.Input(
      repo: try ATIdentifier(string: did),
      collection: AppBskyFeedLike.typeNSID,
      rkey: try RecordKey(keyString: rkey)
    )
    let (code, _) = try await client.com.atproto.repo.deleteRecord(input: input)
    guard appState.userDID == account else { return }
    if (200..<300).contains(code) {
      likeRecordURI = nil
    } else {
      rollbackLike(
        uri: previousLikeURI,
        count: previousCount,
        message: String(
          localized: "Couldn’t unlike this moderation service. Try again.",
          comment: "Error toast when unliking a moderation labeler fails."
        )
      )
    }
  }

  @MainActor
  private func rollbackLike(uri: ATProtocolURI?, count: Int, message: String? = nil) {
    likeRecordURI = uri
    likeCount = count
    if let message {
      showFailureToast(message)
    }
  }

  private func toggleSubscription(shouldSubscribe: Bool) {
    guard canSubscribe, !isSubscriptionBusy else { return }
    let account = appState.userDID
    let manager = appState.preferencesManager
    let did = labeler.creator.did
    isSubscriptionBusy = true

    Task { @MainActor in
      defer {
        if appState.userDID == account, manager.accountDID == account {
          isSubscriptionBusy = false
        }
      }
      do {
        if !appState.moderationPolicy.isConfirmed || appState.moderationPolicy.accountDID != account {
          _ = try await manager.refreshSettingsPreferences(expectedAccountDID: account)
          guard appState.userDID == account, manager.accountDID == account else { return }
        }
        if shouldSubscribe {
          try await manager.addLabeler(did, expectedAccountDID: account)
        } else {
          try await manager.removeLabeler(did, expectedAccountDID: account)
        }
      } catch {
        guard appState.userDID == account, manager.accountDID == account else { return }
        showFailureToast(
          String(
            localized: "Couldn’t update your subscription. Try again.",
            comment: "Error toast when subscribing or unsubscribing from a moderation labeler fails."
          )
        )
      }
    }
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
