import CatbirdMLSCore
import SwiftUI

struct MLSWorkspaceChannelBannersView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  let controller: MLSConversationDetailController

  var body: some View {
    if let progress = self.controller.workspaceChannelContext?.verificationProgress,
      progress.pendingLeaves > 0 || progress.failedLeaves > 0 || !progress.quarantinedLeafIdentities.isEmpty
    {
      let presentation = WorkspaceChannelVerificationPresentation(progress: progress)
      HStack(spacing: Space.sm) {
        WorkspaceChannelVerificationBadge(progress: progress)
        Text(verbatim: presentation.detailMessage)
          .appFont(AppTextRole.caption)
          .foregroundStyle(self.theme.text(.secondary))
          .lineLimit(2)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, Space.md)
      .padding(.vertical, Space.xs)
      .catbirdCard(.panel, radius: .md)
      .accessibilityIdentifier("mls-workspace-d1-verification-status")
    }
    if let scrollbackPresentation = self.controller.workspaceChannelContext?.scrollbackState?.presentation
      ?? self.controller.dataSource?.channelScrollbackState.presentation,
      scrollbackPresentation.needsAttention
    {
      HStack(spacing: Space.sm) {
        WorkspaceChannelScrollbackSourceBadge(presentation: scrollbackPresentation)
        Text(verbatim: scrollbackPresentation.detailMessage)
          .appFont(AppTextRole.caption)
          .foregroundStyle(self.theme.text(.secondary))
          .lineLimit(2)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, Space.md)
      .padding(.vertical, Space.xs)
      .catbirdCard(.panel, radius: .md)
      .accessibilityIdentifier("mls-workspace-scrollback-source-status")
    }
    ForEach(self.controller.workspaceStatusBanners) { banner in
      switch banner {
      case .hostUnreachable, .od1cStaleAllowOutage, .od1cRateLimited, .channelUnlinked,
        .unverifiedWorkspaceBinding:
        CatbirdNotice(
          tone: banner.tone,
          title: Text(verbatim: banner.title),
          message: Text(verbatim: banner.message)
        )
        .accessibilityIdentifier("mls-workspace-banner-\(banner.id)")
      case .rosterDrift(let summary):
        if summary.canReconcile {
          CatbirdNotice(
            tone: banner.tone,
            title: Text(verbatim: banner.title),
            message: Text(verbatim: banner.message),
            actionTitle: Text(
              self.controller.isReconcilingWorkspaceDrift ? "Reconciling…" : "Reconcile",
              comment: "1-tap action to reconcile drifted workspace channel membership."
            ),
            action: {
              Task { @MainActor in
                await self.controller.reconcileWorkspaceDrift(appState: self.appState)
              }
            }
          )
          .accessibilityIdentifier("mls-workspace-banner-roster-drift")
        } else {
          CatbirdNotice(
            tone: banner.tone,
            title: Text(verbatim: banner.title),
            message: Text(verbatim: banner.message)
          )
          .accessibilityIdentifier("mls-workspace-banner-roster-drift")
        }
      }
    }
  }
}

struct MLSPrimaryStatusBannersView: View {
  let controller: MLSConversationDetailController
  let dataSource: MLSConversationDataSource
  let onReviewDevices: () -> Void
  let onReviewPeerKey: (String) -> Void

  var body: some View {
    let showsSecurityBanners =
      !self.controller.unexpectedOwnLeafDeviceIDs.isEmpty
      || !self.controller.peerKeyChangeDIDs.isEmpty
    let blockedNotice =
      self.dataSource.isRemovedFromGroup
      ? nil
      : SendBlockedNotice.notice(
        for: self.dataSource.conversationRecoveryState,
        leave: self.dataSource.leavePresentation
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
    if self.dataSource.isRemovedFromGroup {
      CatbirdNotice(
        tone: .warning,
        title: Text(
          verbatim: MLSRemovedFromConversationCopy.bannerTitle(
            isChannel: self.controller.workspaceChannelContext != nil)),
        message: Text(
          "You can still read your saved messages here, but you can no longer send messages or receive new ones.")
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
}

struct MLSInviteAndMembershipBannersView: View {
  @Environment(AppState.self) private var appState

  let conversationId: String
  let controller: MLSConversationDetailController
  let dataSource: MLSConversationDataSource
  let onSendSoloViaBluesky: (MLSInviteRoutingLink) -> Void
  let onInvitePeople: () -> Void
  let onOpenJoinRequests: () -> Void

  var body: some View {
    let blockedNotice =
      self.dataSource.isRemovedFromGroup
      ? nil
      : SendBlockedNotice.notice(
        for: self.dataSource.conversationRecoveryState,
        leave: self.dataSource.leavePresentation
      )
    let soloLink = MLSSoloGroupInviteBannerStore.shared.link(for: self.conversationId)
    let hasSoloInvite = soloLink?.inviteUrl != nil
    let showsWaitingForMembers =
      self.dataSource.isWaitingForGroupMembers
      && !hasSoloInvite
      && !self.dataSource.isRemovedFromGroup
      && blockedNotice == nil
    let showsAwaitingWelcome =
      MLSAwaitingWelcomeBannerStore.shared.isAwaitingWelcome(self.conversationId)
      || (!self.controller.hasLocalConversationRow
        && !self.dataSource.isPendingRequest
        && !self.dataSource.hasResolvedConsent)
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
}

struct MLSOperationalStatusBannersView: View {
  @Environment(AppState.self) private var appState

  let controller: MLSConversationDetailController
  let uploadKind: MLSBannerUploadKind?
  let syncIncomplete: Bool
  let onCancelPendingCreation: () -> Void
  let onOpenChatCheckup: () -> Void

  var body: some View {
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
    if let uploadKind = self.uploadKind {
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
    if self.syncIncomplete {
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
