import CatbirdMLSCore
import Observation
import SwiftUI

enum MLSBannerUploadKind: Equatable, Sendable {
  case image
  case voice

  var statusText: String {
    switch self {
    case .image:
      return String(
        localized: "Encrypting & uploading image…",
        comment: "Status pill while uploading encrypted image"
      )
    case .voice:
      return String(
        localized: "Encrypting & uploading voice message…",
        comment: "Status pill while uploading encrypted voice message"
      )
    }
  }

  var accessibilityIdentifier: String {
    switch self {
    case .image:
      return "mls-image-uploading-status"
    case .voice:
      return "mls-voice-uploading-status"
    }
  }
}

@MainActor
@Observable
final class MLSBannerUIState {
  var uploadKind: MLSBannerUploadKind?
  var syncIncomplete = false
  var revision = 0

  var isUploading: Bool {
    self.uploadKind != nil
  }
}

/// Cross-platform top status banner stack for encrypted MLS conversations,
/// shared by iOS `MLSConversationViewController` and macOS `MacOSMLSOrdinaryConversationView`.
struct MLSTopBannersView: View {
  @Environment(AppState.self) private var appState
  let conversationId: String
  @Bindable var controller: MLSConversationDetailController
  private let uploadKindProvider: () -> MLSBannerUploadKind?
  private let syncIncompleteProvider: () -> Bool
  private let revisionProvider: () -> Int
  let onReviewDevices: () -> Void
  let onReviewPeerKey: (String) -> Void
  let onSendSoloViaBluesky: (MLSInviteRoutingLink) -> Void
  let onInvitePeople: () -> Void
  let onOpenJoinRequests: () -> Void
  let onCancelPendingCreation: () -> Void
  let onOpenChatCheckup: () -> Void

  init(
    conversationId: String,
    controller: MLSConversationDetailController,
    state: MLSBannerUIState,
    onReviewDevices: @escaping () -> Void,
    onReviewPeerKey: @escaping (String) -> Void,
    onSendSoloViaBluesky: @escaping (MLSInviteRoutingLink) -> Void,
    onInvitePeople: @escaping () -> Void,
    onOpenJoinRequests: @escaping () -> Void,
    onCancelPendingCreation: @escaping () -> Void,
    onOpenChatCheckup: @escaping () -> Void
  ) {
    self.conversationId = conversationId
    self.controller = controller
    self.uploadKindProvider = { state.uploadKind }
    self.syncIncompleteProvider = { state.syncIncomplete }
    self.revisionProvider = { state.revision }
    self.onReviewDevices = onReviewDevices
    self.onReviewPeerKey = onReviewPeerKey
    self.onSendSoloViaBluesky = onSendSoloViaBluesky
    self.onInvitePeople = onInvitePeople
    self.onOpenJoinRequests = onOpenJoinRequests
    self.onCancelPendingCreation = onCancelPendingCreation
    self.onOpenChatCheckup = onOpenChatCheckup
  }

  init(
    conversationId: String,
    controller: MLSConversationDetailController,
    uploadKind: MLSBannerUploadKind?,
    syncIncomplete: Bool,
    onReviewDevices: @escaping () -> Void,
    onReviewPeerKey: @escaping (String) -> Void,
    onSendSoloViaBluesky: @escaping (MLSInviteRoutingLink) -> Void,
    onInvitePeople: @escaping () -> Void,
    onOpenJoinRequests: @escaping () -> Void,
    onCancelPendingCreation: @escaping () -> Void,
    onOpenChatCheckup: @escaping () -> Void
  ) {
    self.conversationId = conversationId
    self.controller = controller
    self.uploadKindProvider = { uploadKind }
    self.syncIncompleteProvider = { syncIncomplete }
    self.revisionProvider = { 0 }
    self.onReviewDevices = onReviewDevices
    self.onReviewPeerKey = onReviewPeerKey
    self.onSendSoloViaBluesky = onSendSoloViaBluesky
    self.onInvitePeople = onInvitePeople
    self.onOpenJoinRequests = onOpenJoinRequests
    self.onCancelPendingCreation = onCancelPendingCreation
    self.onOpenChatCheckup = onOpenChatCheckup
  }

  static func hasAnyBanner(
    conversationId: String,
    controller: MLSConversationDetailController,
    dataSource: MLSConversationDataSource,
    state: MLSBannerUIState,
    syncIncomplete: Bool
  ) -> Bool {
    Self.hasAnyBanner(
      conversationId: conversationId,
      controller: controller,
      dataSource: dataSource,
      isUploading: state.isUploading,
      syncIncomplete: syncIncomplete
    )
  }

  static func hasAnyBanner(
    conversationId: String,
    controller: MLSConversationDetailController,
    dataSource: MLSConversationDataSource,
    isUploading: Bool,
    syncIncomplete: Bool
  ) -> Bool {
    let blockedNotice =
      dataSource.isRemovedFromGroup
      ? nil
      : SendBlockedNotice.notice(
        for: dataSource.conversationRecoveryState,
        leave: dataSource.leavePresentation
      )
    let soloLink = MLSSoloGroupInviteBannerStore.shared.link(for: conversationId)
    let hasSoloInvite = soloLink?.inviteUrl != nil
    let showsWaitingForMembers =
      dataSource.isWaitingForGroupMembers
      && !hasSoloInvite
      && !dataSource.isRemovedFromGroup
      && blockedNotice == nil
    let showsAwaitingWelcome =
      MLSAwaitingWelcomeBannerStore.shared.isAwaitingWelcome(conversationId)
      || (!controller.hasLocalConversationRow
        && !dataSource.isPendingRequest
        && !dataSource.hasResolvedConsent)
    let pendingJoinCount = controller.joinRequests.filter { $0.status == "pending" }.count
    let showsPendingJoinRequests = controller.isInviteLinkAdmin && pendingJoinCount > 0
    let showsSecurityBanners =
      !controller.unexpectedOwnLeafDeviceIDs.isEmpty || !controller.peerKeyChangeDIDs.isEmpty

    return dataSource.isRemovedFromGroup
      || showsSecurityBanners
      || blockedNotice != nil
      || hasSoloInvite
      || showsWaitingForMembers
      || showsAwaitingWelcome
      || showsPendingJoinRequests
      || controller.pendingCreationStatus != nil
      || controller.groupInfoError != nil
      || isUploading
      || syncIncomplete
  }

  private var topPadding: CGFloat {
    #if os(iOS)
      ChatConversationHeaderMetrics.overhang
    #else
      Space.sm
    #endif
  }

  var body: some View {
    self.bannerContent(revision: self.revisionProvider())
  }

  @ViewBuilder
  private func bannerContent(revision _: Int) -> some View {
    let uploadKind = self.uploadKindProvider()
    let syncIncomplete = self.syncIncompleteProvider()
    if let dataSource = self.controller.dataSource,
      Self.hasAnyBanner(
        conversationId: self.conversationId,
        controller: self.controller,
        dataSource: dataSource,
        isUploading: uploadKind != nil,
        syncIncomplete: syncIncomplete
      )
    {
      VStack(spacing: Space.sm) {
        self.primaryStatusBanners(for: dataSource)
        self.inviteAndMembershipBanners(for: dataSource)
        self.operationalStatusBanners(uploadKind: uploadKind, syncIncomplete: syncIncomplete)
      }
      .padding(.top, self.topPadding)
      .padding(.horizontal, Space.md)
      .padding(.bottom, Space.xs)
    }
  }

  @ViewBuilder
  private func primaryStatusBanners(for dataSource: MLSConversationDataSource) -> some View {
    let showsSecurityBanners =
      !self.controller.unexpectedOwnLeafDeviceIDs.isEmpty
      || !self.controller.peerKeyChangeDIDs.isEmpty
    let blockedNotice =
      dataSource.isRemovedFromGroup
      ? nil
      : SendBlockedNotice.notice(
        for: dataSource.conversationRecoveryState,
        leave: dataSource.leavePresentation
      )

    if showsSecurityBanners {
      MLSConversationSecurityBanners(
        unexpectedOwnLeafDeviceIDs: self.controller.unexpectedOwnLeafDeviceIDs,
        peerKeyChangeDIDs: self.controller.peerKeyChangeDIDs,
        peerDisplayName: { self.controller.peerDisplayName(for: $0) },
        onReviewDevices: self.onReviewDevices,
        onReviewPeerKey: self.onReviewPeerKey
      )
    }
    if dataSource.isRemovedFromGroup {
      CatbirdNotice(
        tone: .warning,
        title: "You Were Removed From This Group",
        message:
          "You can still read your saved messages here, but you can no longer send messages or receive new ones."
      )
      .accessibilityIdentifier("mls-removed-from-group-banner")
    } else if let blockedNotice {
      CatbirdNotice(
        tone: blockedNotice.isError ? .error : .warning,
        title: Text(blockedNotice.title),
        message: Text(blockedNotice.detail)
      )
      .accessibilityIdentifier("mls-send-blocked-banner")
    }
  }

  @ViewBuilder
  private func inviteAndMembershipBanners(for dataSource: MLSConversationDataSource) -> some View {
    let blockedNotice =
      dataSource.isRemovedFromGroup
      ? nil
      : SendBlockedNotice.notice(
        for: dataSource.conversationRecoveryState,
        leave: dataSource.leavePresentation
      )
    let soloLink = MLSSoloGroupInviteBannerStore.shared.link(for: self.conversationId)
    let hasSoloInvite = soloLink?.inviteUrl != nil
    let showsWaitingForMembers =
      dataSource.isWaitingForGroupMembers
      && !hasSoloInvite
      && !dataSource.isRemovedFromGroup
      && blockedNotice == nil
    let showsAwaitingWelcome =
      MLSAwaitingWelcomeBannerStore.shared.isAwaitingWelcome(self.conversationId)
      || (!self.controller.hasLocalConversationRow
        && !dataSource.isPendingRequest
        && !dataSource.hasResolvedConsent)
    let pendingJoinCount = self.controller.joinRequests.filter { $0.status == "pending" }.count

    if let soloLink, let inviteURL = soloLink.inviteUrl {
      self.soloInviteBanner(soloLink: soloLink, inviteURL: inviteURL)
    } else if showsWaitingForMembers {
      self.waitingForMembersBanner
    }
    if showsAwaitingWelcome {
      MLSAwaitingWelcomeBanner(
        groupName: self.controller.groupTitle
          ?? MLSAwaitingWelcomeBannerStore.shared.awaitingTitle(for: self.conversationId)
          ?? String(
            localized: "this group",
            comment: "Fallback group name in waiting-for-Welcome banner"
          )
      )
    }
    if self.controller.isInviteLinkAdmin && pendingJoinCount > 0 {
      MLSPendingJoinRequestsPill(pendingCount: pendingJoinCount, onReview: self.onOpenJoinRequests)
    }
  }

  private func soloInviteBanner(soloLink: InviteLinkInfo, inviteURL: String) -> some View {
    MLSSoloGroupInviteHeroBanner(
      groupTitle: self.controller.groupTitle
        ?? String(localized: "New Group", comment: "Fallback title for solo invite banner"),
      inviteURLString: inviteURL,
      mode: soloLink.mode,
      onCopyFeedback: {
        self.appState.toastManager.show(
          ToastItem(
            message: String(
              localized: "Invite link copied",
              comment: "Toast shown when copying solo group invite link"
            ),
            icon: "checkmark.circle.fill"
          )
        )
      },
      onSendViaBlueskyDM: {
        if let inviteLink = MLSInviteRoutingLink(soloLink) {
          self.onSendSoloViaBluesky(inviteLink)
        }
      },
      onDismiss: {
        MLSSoloGroupInviteBannerStore.shared.dismiss(for: self.conversationId)
      }
    )
  }

  private var waitingForMembersBanner: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      CatbirdNotice(
        tone: .info,
        title: Text(
          "Waiting for Members",
          comment: "Banner title in an encrypted group before any other member joins"
        ),
        message: Text(
          "Messages can be sent once at least one other person joins this encrypted group.",
          comment: "Banner body explaining why sending is paused until another member joins"
        )
      )
      if self.controller.isInviteLinkAdmin {
        Button(action: self.onInvitePeople) {
          Label("Invite People", systemImage: "person.badge.plus")
        }
        .buttonStyle(.catbird(.tonal, size: .sm))
        .accessibilityIdentifier("mlsThread.waitingInvitePeople")
      }
    }
    .accessibilityIdentifier("mlsThread.waitingForMembersBanner")
  }

  @ViewBuilder
  private func operationalStatusBanners(
    uploadKind: MLSBannerUploadKind?,
    syncIncomplete: Bool
  ) -> some View {
    if let pendingCreationStatus = self.controller.pendingCreationStatus {
      MLSPendingGroupCreationBanner(
        status: pendingCreationStatus,
        isBusy: self.controller.isMutatingPendingCreation,
        onRetry: {
          Task { await self.controller.retryPendingCreation(appState: self.appState) }
        },
        onCancel: self.onCancelPendingCreation
      )
    }
    if let groupInfoError = self.controller.groupInfoError {
      CatbirdNotice(
        tone: .danger,
        message: Text(verbatim: groupInfoError),
        onDismiss: { self.controller.groupInfoError = nil }
      )
    }
    if let uploadKind {
      HStack(spacing: Space.xs) {
        ProgressView()
          .controlSize(.small)
        Text(verbatim: uploadKind.statusText)
          .appFont(AppTextRole.footnote)
      }
      .padding(.horizontal, Space.sm)
      .padding(.vertical, Space.xs)
      .catbirdGlass(.regular, in: Capsule())
      .accessibilityIdentifier(uploadKind.accessibilityIdentifier)
    }
    if syncIncomplete {
      Button(action: self.onOpenChatCheckup) {
        Label(
          "Couldn’t update this conversation. Tap to check chat.",
          systemImage: "exclamationmark.arrow.triangle.2.circlepath"
        )
        .appFont(AppTextRole.footnote)
      }
      .buttonStyle(.catbird(.tonal, size: .sm))
      .accessibilityHint(Text("Opens Chat Checkup, which tries again and shows what’s wrong."))
      .accessibilityIdentifier("mls-sync-incomplete-status")
    }
  }
}
