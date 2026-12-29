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

  #if os(macOS)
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
  #endif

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

    let showsVerificationBanner: Bool = {
      guard let progress = controller.workspaceChannelContext?.verificationProgress else { return false }
      return progress.pendingLeaves > 0
        || progress.failedLeaves > 0
        || !progress.quarantinedLeafIdentities.isEmpty
    }()

    let showsScrollbackBanner =
      (controller.workspaceChannelContext?.scrollbackState?.presentation
        ?? dataSource.channelScrollbackState.presentation) != nil

    return dataSource.isRemovedFromGroup
      || showsSecurityBanners
      || blockedNotice != nil
      || hasSoloInvite
      || showsWaitingForMembers
      || showsAwaitingWelcome
      || showsPendingJoinRequests
      || controller.pendingCreationStatus != nil
      || controller.groupInfoError != nil
      || !controller.workspaceStatusBanners.isEmpty
      || showsVerificationBanner
      || showsScrollbackBanner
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
        MLSWorkspaceChannelBannersView(controller: self.controller)
        MLSPrimaryStatusBannersView(
          controller: self.controller,
          dataSource: dataSource,
          onReviewDevices: self.onReviewDevices,
          onReviewPeerKey: self.onReviewPeerKey
        )
        MLSInviteAndMembershipBannersView(
          conversationId: self.conversationId,
          controller: self.controller,
          dataSource: dataSource,
          onSendSoloViaBluesky: self.onSendSoloViaBluesky,
          onInvitePeople: self.onInvitePeople,
          onOpenJoinRequests: self.onOpenJoinRequests
        )
        MLSOperationalStatusBannersView(
          controller: self.controller,
          uploadKind: uploadKind,
          syncIncomplete: syncIncomplete,
          onCancelPendingCreation: self.onCancelPendingCreation,
          onOpenChatCheckup: self.onOpenChatCheckup
        )
      }
      .padding(.top, self.topPadding)
      .padding(.horizontal, Space.md)
      .padding(.bottom, Space.xs)
    }
  }
}
