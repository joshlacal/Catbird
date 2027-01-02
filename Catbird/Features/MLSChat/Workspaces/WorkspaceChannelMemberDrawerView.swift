import CatbirdMLSCore
import SwiftUI

/// Identifiable sheet item wrapper so `.sheet(item:)` always binds the exact tapped channel.
struct WorkspaceChannelMemberDrawerTarget: Identifiable {
  let workspace: WorkspaceSummary
  let channel: ChannelRecordDto

  var id: String { "\(workspace.groupDid)::\(channel.conversationId)" }
}

/// Compact non-blocking D-1 background verification badge (`Spec §6.4 #4`).
struct WorkspaceChannelVerificationBadge: View {
  let progress: ChannelVerificationProgress

  private var presentation: WorkspaceChannelVerificationPresentation {
    WorkspaceChannelVerificationPresentation(progress: progress)
  }

  var body: some View {
    CatbirdBadge(
      Text(verbatim: presentation.badgeText),
      systemImage: presentation.systemImage,
      tone: presentation.tone
    )
    .accessibilityLabel(Text(verbatim: "\(presentation.badgeText). \(presentation.detailMessage)"))
    .accessibilityIdentifier("workspaces.channel.verificationBadge")
  }
}

/// Per-channel push notification mode picker (`all | mentions | muted`, default `mentions` >50 members).
struct WorkspaceChannelNotificationPicker: View {
  @Environment(\.catbirdTheme) private var theme

  let channelName: String
  let memberCount: UInt32
  let selection: ChannelNotificationMode
  var title: LocalizedStringKey = "Notifications"
  let onSelect: (ChannelNotificationMode) -> Void

  var body: some View {
    Picker(
      selection: Binding(
        get: { selection },
        set: { nextMode in
          guard nextMode != selection else { return }
          onSelect(nextMode)
        }
      )
    ) {
      ForEach(WorkspaceChannelNotificationPresentation.allModes, id: \.self) { mode in
        Text(verbatim: WorkspaceChannelNotificationPresentation.label(for: mode))
          .tag(mode)
      }
    } label: {
      Text(title)
        .appFont(AppTextRole.body)
        .foregroundStyle(theme.text(.primary))
    }
    .accessibilityIdentifier("workspaces.channel.notificationPicker.\(channelName)")
    .accessibilityHint(
      memberCount > ChannelNotificationMode.defaultMentionsMemberThreshold
        ? "Channels with over 50 members default to Mentions Only."
        : ""
    )
  }
}

/// Paginated channel Member Drawer with cursor pagination, `409 SnapshotChanged` restart,
/// dormant-leaf badges, non-blocking D-1 verification status, and per-channel notification mode.
struct WorkspaceChannelMemberDrawerView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dismiss) private var dismiss

  @Bindable var store: WorkspaceStore
  let workspace: WorkspaceSummary
  let channel: ChannelRecordDto
  @State private var rosterState: WorkspaceChannelRosterState

  init(
    store: WorkspaceStore,
    workspace: WorkspaceSummary,
    channel: ChannelRecordDto,
    rosterState: WorkspaceChannelRosterState? = nil
  ) {
    self.store = store
    self.workspace = workspace
    self.channel = channel
    self._rosterState = State(
      initialValue: rosterState ?? WorkspaceChannelRosterState(conversationId: channel.conversationId)
    )
  }

  private var canManageDormantLeaves: Bool {
    workspace.viewerMlsRole == .admin || workspace.viewerMlsRole == .moderator
  }

  private var effectiveMemberCount: UInt32 {
    max(rosterState.memberCount, UInt32(clamping: workspace.memberCount))
  }

  private var verificationProgress: ChannelVerificationProgress? {
    store.channelVerificationByConversationID[channel.conversationId]
  }

  private var notificationMode: ChannelNotificationMode {
    store.effectiveNotificationMode(
      for: channel.conversationId,
      memberCount: effectiveMemberCount
    )
  }

  var body: some View {
    NavigationStack {
      SettingsForm {
        overviewSection
        verificationSection
        notificationsSection
        membersSection
      }
      .navigationTitle(Text(verbatim: "#\(channel.name)"))
      .catbirdSheetToolbar(
        cancelTitle: "Done",
        onCancel: { dismiss() }
      )
    }
    .catbirdSheetChrome(detents: [.large])
    .accessibilityIdentifier("workspaces.memberDrawer")
    .task(id: channel.conversationId) {
      await rosterState.loadInitial(appState: appState, store: store)
      await store.loadChannelScalingState(
        appState: appState,
        conversationId: channel.conversationId,
        memberCount: effectiveMemberCount
      )
    }
  }

  private var overviewSection: some View {
    Section {
      LabeledContent("Members") {
        Text(verbatim: "\(effectiveMemberCount)")
          .appFont(AppTextRole.body.monospacedDigits())
          .foregroundStyle(theme.text(.secondary))
      }

      if rosterState.leafCount > 0 {
        LabeledContent("Active Devices") {
          Text(verbatim: "\(rosterState.leafCount)")
            .appFont(AppTextRole.body.monospacedDigits())
            .foregroundStyle(theme.text(.secondary))
        }
      }

      if rosterState.totalDormantLeafCount > 0 {
        LabeledContent("Dormant Devices (60d+)") {
          CatbirdBadge(
            Text(verbatim: "\(rosterState.totalDormantLeafCount) Dormant"),
            systemImage: "moon.zzz.fill",
            tone: .neutral
          )
        }
      }

      if canManageDormantLeaves && rosterState.totalDormantLeafCount > 0 {
        Button {
          Task { await rosterState.cleanupDormantLeaves(appState: appState, store: store) }
        } label: {
          Text("Clean Up Dormant Devices")
        }
        .buttonStyle(.catbird(.tonal, size: .sm, fullWidth: true, isLoading: rosterState.isCleaningUpDormant))
        .accessibilityIdentifier("workspaces.memberDrawer.cleanupDormant")
      }

      if let removed = rosterState.lastCleanupRemovedCount, removed > 0 {
        CatbirdNotice(
          tone: .success,
          message: Text(
            "Removed \(removed) unused devices. Everyone is still in the channel.",
            comment: "Confirmation notice after dormant leaf cleanup."
          )
        )
        .catbirdNoticeRow()
      }
    } header: {
      CatbirdSectionHeader("Channel Roster")
    }
  }

  @ViewBuilder
  private var verificationSection: some View {
    if let progress = verificationProgress {
      let presentation = WorkspaceChannelVerificationPresentation(progress: progress)
      Section {
        VStack(alignment: .leading, spacing: Space.sm) {
          HStack(spacing: Space.sm) {
            WorkspaceChannelVerificationBadge(progress: progress)
            Spacer(minLength: Space.xs)
            if presentation.isVerifying {
              Button("Verify Next") {
                Task {
                  _ = await store.advanceChannelVerificationBacklog(
                    appState: appState,
                    conversationId: channel.conversationId
                  )
                }
              }
              .buttonStyle(.catbird(.quiet, size: .sm))
              .disabled(store.advancingVerificationConversationIDs.contains(channel.conversationId))
            }
          }

          Text(verbatim: presentation.detailMessage)
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
        }
        .padding(.vertical, Space.xs)
      } header: {
        CatbirdSectionHeader("Device Verification")
      }
    }
  }

  private var notificationsSection: some View {
    Section {
      WorkspaceChannelNotificationPicker(
        channelName: channel.name,
        memberCount: effectiveMemberCount,
        selection: notificationMode,
        title: "Push Alerts",
        onSelect: { mode in
          Task {
            _ = await store.setChannelNotificationMode(
              appState: appState,
              conversationId: channel.conversationId,
              mode: mode
            )
          }
        }
      )
      if effectiveMemberCount > ChannelNotificationMode.defaultMentionsMemberThreshold,
        notificationMode == .mentions
      {
        Text("Channels with over 50 members default to Mentions Only.")
          .appFont(AppTextRole.caption)
          .foregroundStyle(theme.text(.secondary))
      }
      Text(verbatim: WorkspaceChannelNotificationPresentation.detail(for: notificationMode))
        .appFont(AppTextRole.footnote)
        .foregroundStyle(theme.text(.secondary))
    } header: {
      CatbirdSectionHeader("Notifications")
    }
  }

  private var membersSection: some View {
    Section {
      if rosterState.isLoadingInitial && rosterState.rows.isEmpty {
        HStack(spacing: Space.md) {
          BirdSpinner(size: AvatarSize.sm)
          Text("Loading members…")
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
        }
        .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .center)
      } else if let errorText = rosterState.errorMessage, rosterState.rows.isEmpty {
        CatbirdNotice(
          tone: .danger,
          title: Text("Couldn’t Load Members"),
          message: Text(verbatim: errorText),
          actionTitle: Text("Retry"),
          action: {
            Task { await rosterState.loadInitial(appState: appState, store: store) }
          }
        )
        .catbirdNoticeRow()
      } else if rosterState.rows.isEmpty {
        CatbirdEmptyState(
          "No Members Loaded",
          message: "Pull to refresh or reopen once the channel roster syncs."
        )
      } else {
        ForEach(rosterState.rows) { row in
          WorkspaceChannelMemberRowView(row: row)
            .onAppear {
              if row.id == rosterState.rows.last?.id && rosterState.hasMore {
                Task { await rosterState.loadNextPage(appState: appState, store: store) }
              }
            }
        }

        if let errorText = rosterState.errorMessage {
          CatbirdNotice(
            tone: .warning,
            message: Text(verbatim: errorText),
            actionTitle: Text("Retry"),
            action: {
              Task { await rosterState.loadNextPage(appState: appState, store: store) }
            }
          )
          .catbirdNoticeRow()
        }

        if rosterState.hasMore {
          Button {
            Task { await rosterState.loadNextPage(appState: appState, store: store) }
          } label: {
            Text("Load More Members")
          }
          .buttonStyle(.catbird(.tonal, size: .md, fullWidth: true, isLoading: rosterState.isLoadingMore))
          .accessibilityIdentifier("workspaces.memberDrawer.loadMore")
        }
      }
    } header: {
      HStack(spacing: Space.sm) {
        CatbirdSectionHeader("Members")
        Spacer(minLength: Space.xs)
        Button("Refresh") {
          Task { await rosterState.loadInitial(appState: appState, store: store) }
        }
        .buttonStyle(.catbird(.quiet, size: .sm))
        .accessibilityIdentifier("workspaces.memberDrawer.refresh")
      }
    }
  }
}

private struct WorkspaceChannelMemberRowView: View {
  @Environment(\.catbirdTheme) private var theme

  let row: WorkspaceChannelMemberRowModel
  @State private var profile = WorkspacePersonProfile()

  var body: some View {
    HStack(spacing: Space.md) {
      CatbirdAvatar(
        url: profile.avatarURL,
        displayName: profile.displayName,
        handle: profile.handle,
        size: AvatarSize.sm,
        did: row.participant.userDid
      )

      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(verbatim: profile.title(did: row.participant.userDid))
          .appFont(AppTextRole.subheadline.weight(.medium))
          .foregroundStyle(theme.text(.primary))
          .lineLimit(1)
          .truncationMode(.middle)

        HStack(spacing: Space.xs) {
          Text(verbatim: "\(row.participant.leafCount) \(row.participant.leafCount == 1 ? "device" : "devices")")
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.secondary))

          if let roleName = row.roleDisplayName {
            CatbirdBadge(
              Text(verbatim: roleName),
              systemImage: row.roleSymbol,
              tone: .accent
            )
          }

          if row.hasDormantLeaves {
            CatbirdBadge(
              Text(verbatim: row.allLeavesDormant ? "Dormant" : "\(row.dormantLeafCount) Dormant"),
              systemImage: "moon.zzz.fill",
              tone: .neutral
            )
            .accessibilityIdentifier("workspaces.memberDrawer.dormantBadge.\(row.id)")
          }
        }
      }

      Spacer(minLength: Space.xs)
    }
    .frame(minHeight: ControlHeight.minHitTarget)
    .workspacePersonProfile(did: row.participant.userDid, into: $profile)
    .accessibilityIdentifier("workspaces.memberDrawer.row.\(row.id)")
  }
}
