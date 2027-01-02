import CatbirdMLSCore
import SwiftUI

/// Column 2 Category & `#channel` sidebar for an Atmosphere Group workspace.
struct WorkspaceChannelSidebarView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  @Bindable var store: WorkspaceStore
  let selectedConversationID: String?
  let onSelectChannel: (WorkspaceSummary, ChannelRecordDto) -> Void
  let onOpenWorkspaceSettings: (WorkspaceSummary) -> Void
  let onEnableActingGroupChannels: (JoinedGroupWithoutChannels) -> Void

  @State private var editTarget: WorkspaceChannelEditTarget?
  @State private var newChannelTarget: WorkspaceSettingsTarget?
  /// A channel made in the sheet, opened once the sheet has gone.
  @State private var createdChannel: ChannelRecordDto?

  var body: some View {
    Group {
      if let workspace = store.activeWorkspace {
        workspaceChannelList(workspace)
      } else if store.isLoading {
        VStack(spacing: Space.md) {
          BirdSpinner(size: AvatarSize.md)
          Text("Loading workspace…")
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if let placeholder = store.actingGroupPlaceholder,
        store.selection == .workspace(placeholder.groupDid)
      {
        uninitializedActingGroupView(placeholder)
      } else {
        CatbirdEmptyState(
          "Select a Workspace",
          message: "Pick a workspace from the rail or create a new one."
        ) {
          EmptyView()
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(theme.surface(.canvas))
    .sheet(item: $editTarget) { target in
      WorkspaceChannelEditSheet(store: store, target: target)
        .environment(appState)
    }
    .sheet(item: $newChannelTarget, onDismiss: openCreatedChannel) { target in
      WorkspaceNewChannelSheet(store: store, workspace: target.workspace) { channel in
        createdChannel = channel
      }
      .environment(appState)
    }
  }

  private func openCreatedChannel() {
    guard let channel = createdChannel, let workspace = store.activeWorkspace else { return }
    createdChannel = nil
    onSelectChannel(workspace, channel)
  }

  private func workspaceChannelList(_ workspace: WorkspaceSummary) -> some View {
    VStack(spacing: 0) {
      workspaceHeader(workspace)
      CatbirdHairline(axis: .horizontal)

      ScrollView {
        LazyVStack(alignment: .leading, spacing: Space.sm) {
          WorkspaceSidebarBanners(store: store, workspace: workspace)

          if workspace.channels.isEmpty {
            WorkspaceNoChannelsView(canCreate: workspace.viewerMlsRole == .admin) {
              newChannelTarget = WorkspaceSettingsTarget(workspace: workspace)
            }
          }

          let uncategorized = channels(in: workspace, categoryRkey: nil)
          if !uncategorized.isEmpty {
            channelRowsStack(uncategorized, in: workspace)
              .padding(.top, Space.sm)
          }

          if !workspace.channels.isEmpty {
            ForEach(workspace.categories.sorted(by: { $0.order < $1.order }), id: \.rkey) { category in
              categorySection(category, in: workspace)
            }
          }
          WorkspaceSidebarAdminRow(workspace: workspace, onOpen: onOpenWorkspaceSettings)
        }
        .padding(.bottom, Space.xxl)
      }
      .refreshable {
        await store.refreshIfPermitted(appState: appState)
      }
    }
    .accessibilityIdentifier("workspaces.channelSidebar")
  }

  private func workspaceHeader(_ workspace: WorkspaceSummary) -> some View {
    HStack(alignment: .center, spacing: Space.sm) {
      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(verbatim: workspace.displayName)
          .appFont(AppTextRole.sectionHeading)
          .foregroundStyle(theme.text(.primary))
          .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 1)

        HStack(spacing: Space.xs) {
          if let cleanHandle = GroupSessionPresentation.sanitizedHandle(workspace.handle) {
            Text(verbatim: "@\(cleanHandle)")
              .appFont(AppTextRole.caption)
              .foregroundStyle(theme.text(.secondary))
              .lineLimit(1)
          }
          if CatbirdWorkspaceDefaults.isCustomHost(workspace.hostOrigin) {
            CatbirdBadge(
              Text(verbatim: CatbirdWorkspaceDefaults.shortHostLabel(for: workspace.hostOrigin)),
              systemImage: "server.rack",
              tone: .neutral,
              wraps: dynamicTypeSize.isAccessibilitySize
            )
          }
        }
      }

      Spacer(minLength: Space.xs)

      if workspace.viewerMlsRole == .admin {
        CatbirdIconButton(
          systemImage: "plus",
          label: Text("New Channel", comment: "Accessibility label for the button that adds a channel."),
          size: .sm,
          style: .quiet
        ) {
          newChannelTarget = WorkspaceSettingsTarget(workspace: workspace)
        }
        .accessibilityIdentifier("workspaces.sidebar.newChannel")
      }

      CatbirdIconButton(
        systemImage: "gearshape",
        label: Text("Workspace Settings", comment: "Accessibility label for workspace settings button."),
        size: .sm,
        style: .quiet
      ) {
        onOpenWorkspaceSettings(workspace)
      }
      .accessibilityIdentifier("workspaces.sidebar.settings")
    }
    .padding(.horizontal, Space.md)
    .padding(.vertical, Space.sm)
    .frame(minHeight: ControlHeight.minHitTarget)
  }

  private func categorySection(_ category: CategoryRecordDto, in workspace: WorkspaceSummary) -> some View {
    let isCollapsed = store.isCategoryCollapsed(workspaceDID: workspace.groupDid, category: category)
    let categoryChannels = channels(in: workspace, categoryRkey: category.rkey)

    return VStack(alignment: .leading, spacing: Space.xs) {
      Button {
        store.toggleCategory(workspaceDID: workspace.groupDid, categoryRkey: category.rkey)
      } label: {
        HStack(spacing: Space.xs) {
          Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
            .catbirdSymbol(.inline, weight: .semibold)
            .foregroundStyle(theme.text(.tertiary))
            .accessibilityHidden(true)

          Text(verbatim: category.name)
            .appFont(AppTextRole.caption.weight(.semibold))
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)

          Spacer(minLength: Space.xs)
        }
        .padding(.horizontal, Space.md)
        .frame(minHeight: ControlHeight.minHitTarget)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityAddTraits(.isHeader)
      .accessibilityIdentifier("workspaces.category.\(category.rkey)")

      if !isCollapsed {
        channelRowsStack(categoryChannels, in: workspace)
          .catbirdTransition(.opacity)
      }
    }
    .catbirdAnimation(Motion.instant, value: isCollapsed)
  }

  private func channelRowsStack(_ items: [ChannelRecordDto], in workspace: WorkspaceSummary) -> some View {
    VStack(spacing: Space.xs) {
      ForEach(items, id: \.rkey) { channel in
        WorkspaceChannelRowView(
          presentation: makeRowPresentation(for: channel),
          onTap: {
            store.clearChannelUnread(conversationID: channel.conversationId)
            onSelectChannel(workspace, channel)
          },
          onEdit: workspace.viewerMlsRole == .admin
            ? { editTarget = WorkspaceChannelEditTarget(workspace: workspace, channel: channel) }
            : nil,
          onMarkRead: {
            Task { await store.markChannelRead(appState: appState, conversationID: channel.conversationId) }
          }
        )
      }
    }
    .padding(.horizontal, Space.sm)
  }

  private func makeRowPresentation(for channel: ChannelRecordDto) -> WorkspaceChannelRowPresentation {
    let bindingWarning: Bool
    if case .verified = channel.bindingStatus {
      bindingWarning = false
    } else {
      bindingWarning = true
    }
    let hasDrift = store.driftReportsByConversationID[channel.conversationId]?.hasActionableDrift == true
    return WorkspaceChannelRowPresentation(
      channel: channel,
      isSelected: selectedConversationID == channel.conversationId,
      unreadCount: store.channelUnreadCounts[channel.conversationId] ?? 0,
      mentionCount: store.channelMentionCounts[channel.conversationId] ?? 0,
      isMuted: store.mutedChannelIDs.contains(channel.conversationId),
      hasWarning: bindingWarning || hasDrift
    )
  }

  private func uninitializedActingGroupView(_ group: JoinedGroupWithoutChannels) -> some View {
    CatbirdEmptyState(
      "Enable Encrypted Channels",
      message:
        "Turn on end-to-end encrypted channels for \(group.displayName). Messages use \(store.sessionResolution.memberDisplayLabel)."
    ) {
      if group.viewerIsAdmin {
        Button {
          onEnableActingGroupChannels(group)
        } label: {
          Text("Enable Channels")
        }
        .buttonStyle(.catbird(.primary, size: .md, isLoading: store.isSubmitting))
        .accessibilityIdentifier("workspaces.actingGroup.enableChannels")
      } else {
        CatbirdNotice(
          tone: .info,
          message: Text(
            "Ask an admin of \(group.displayName) to enable channels for this group.",
            comment: "Notice shown to non-admin acting in a group without channels."
          )
        )
      }
    }
  }

  private func channels(in workspace: WorkspaceSummary, categoryRkey: String?) -> [ChannelRecordDto] {
    workspace.channels
      .filter { $0.categoryRkey == categoryRkey }
      .sorted { $0.order < $1.order }
  }
}
