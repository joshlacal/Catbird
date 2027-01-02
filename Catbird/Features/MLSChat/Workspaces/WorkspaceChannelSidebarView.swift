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
  }

  private func workspaceChannelList(_ workspace: WorkspaceSummary) -> some View {
    VStack(spacing: 0) {
      workspaceHeader(workspace)
      CatbirdHairline(axis: .horizontal)

      ScrollView {
        LazyVStack(alignment: .leading, spacing: Space.sm) {
          sidebarBanners(for: workspace)

          let uncategorized = channels(in: workspace, categoryRkey: nil)
          if !uncategorized.isEmpty {
            channelRowsStack(uncategorized, in: workspace)
              .padding(.top, Space.sm)
          }

          ForEach(workspace.categories.sorted(by: { $0.order < $1.order }), id: \.rkey) { category in
            categorySection(category, in: workspace)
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

  @ViewBuilder
  private func sidebarBanners(for workspace: WorkspaceSummary) -> some View {
    if let errorText = store.statusBannerError {
      CatbirdNotice(
        tone: .danger,
        message: Text(verbatim: errorText),
        onDismiss: { store.statusBannerError = nil }
      )
      .padding(.horizontal, Space.md)
      .padding(.top, Space.sm)
    }

    if let outageReason = store.hostOutageByGroupDID[workspace.groupDid] {
      CatbirdNotice(
        tone: .warning,
        title: Text("Workspace host unreachable", comment: "Outage banner title in workspace sidebar."),
        message: Text(verbatim: outageReason)
      )
      .padding(.horizontal, Space.md)
      .padding(.top, Space.sm)
    }

    if let actingBanner = store.sessionResolution.actingAsBannerLabel,
      store.sessionResolution.actingGroupDID == workspace.groupDid
    {
      CatbirdNotice(
        tone: .info,
        message: Text(
          "\(actingBanner). Encrypted messages use \(store.sessionResolution.memberDisplayLabel).",
          comment: "Banner clarifying that acting as a group routes MLS to the approving member."
        )
      )
      .padding(.horizontal, Space.md)
      .padding(.top, Space.xs)
    }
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

private struct WorkspaceChannelRowPresentation {
  let channel: ChannelRecordDto
  let isSelected: Bool
  let unreadCount: Int
  let mentionCount: Int
  let isMuted: Bool
  let hasWarning: Bool

  var isRoleGated: Bool { !channel.spaceUri.hasSuffix("/default") }
  var isRestrictedPost: Bool { channel.postPolicy != .allMembers }
  var isUnreadActive: Bool { unreadCount > 0 && !isMuted }

  var leadingSymbol: String {
    if isRoleGated { return "lock.fill" }
    if isRestrictedPost { return "megaphone.fill" }
    return "number"
  }

  var accessibilityLabel: Text {
    var descriptors: [String] = []
    if isRoleGated { descriptors.append(String(localized: "private channel")) }
    if isRestrictedPost { descriptors.append(String(localized: "announcements")) }
    if channel.archived { descriptors.append(String(localized: "archived")) }
    if unreadCount > 0 { descriptors.append(String(localized: "unread")) }
    if descriptors.isEmpty {
      return Text(verbatim: "#\(channel.name)")
    }
    return Text(verbatim: "#\(channel.name), \(descriptors.joined(separator: ", "))")
  }
}

private struct WorkspaceChannelRowView: View {
  let presentation: WorkspaceChannelRowPresentation
  let onTap: () -> Void

  @Environment(\.catbirdTheme) private var theme
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize

  var body: some View {
    Button(action: onTap) {
      Group {
        if dynamicTypeSize.isAccessibilitySize {
          VStack(alignment: .leading, spacing: Space.xs) {
            titleLine
            accessoryBadges
          }
        } else {
          HStack(spacing: Space.sm) {
            titleLine
            Spacer(minLength: Space.xs)
            accessoryBadges
          }
        }
      }
      .padding(.horizontal, Space.md)
      .padding(.vertical, Space.sm)
      .frame(maxWidth: .infinity, minHeight: ControlHeight.minHitTarget, alignment: .leading)
      .background {
        if presentation.isSelected {
          Radius.md.shape
            .fill(theme.surface(.elevated))
        }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(presentation.isSelected ? .isSelected : [])
    .accessibilityLabel(presentation.accessibilityLabel)
    .accessibilityIdentifier("workspaces.channel.\(presentation.channel.rkey)")
  }

  private var titleLine: some View {
    HStack(spacing: Space.sm) {
      Image(systemName: presentation.leadingSymbol)
        .catbirdSymbol(.compact, weight: .semibold)
        .foregroundStyle(
          presentation.isSelected
            ? theme.accentChrome
            : (presentation.isMuted || presentation.channel.archived ? theme.text(.tertiary) : theme.text(.secondary))
        )
        .frame(width: IconSize.md)
        .accessibilityHidden(true)

      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(verbatim: presentation.channel.name)
          .appFont(
            AppTextRole.body.weight(presentation.isUnreadActive || presentation.isSelected ? .semibold : .regular)
          )
          .foregroundStyle(
            presentation.channel.archived || presentation.isMuted ? theme.text(.secondary) : theme.text(.primary)
          )
          .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)

        if let topic = presentation.channel.topic?.trimmingCharacters(in: .whitespacesAndNewlines),
          !topic.isEmpty
        {
          Text(verbatim: topic)
            .appFont(AppTextRole.caption)
            .foregroundStyle(theme.text(.tertiary))
            .lineLimit(1)
        }
      }
    }
  }

  private var accessoryBadges: some View {
    HStack(spacing: Space.xs) {
      if presentation.channel.archived {
        Image(systemName: "archivebox")
          .catbirdSymbol(.inline)
          .foregroundStyle(theme.text(.tertiary))
      }
      if presentation.isMuted {
        Image(systemName: "bell.slash")
          .catbirdSymbol(.inline)
          .foregroundStyle(theme.text(.tertiary))
      }
      if presentation.hasWarning {
        Image(systemName: "exclamationmark.triangle.fill")
          .catbirdSymbol(.inline)
          .foregroundStyle(theme.semantic(.warning))
      }
      if presentation.mentionCount > 0 && !presentation.isMuted {
        CatbirdNewCount(count: presentation.mentionCount)
      } else if presentation.unreadCount > 0 && !presentation.isMuted {
        CatbirdNewDot()
      }
    }
  }
}
