import CatbirdMLSCore
import SwiftUI

/// Vertical Workspace Rail (`56pt` on iPhone/iPad, `60pt` on macOS) displaying:
/// 1. DMs & Private Groups icon at top with aggregate unread badge (`CatbirdNewCount`, cinnamon)
/// 2. Hairline divider
/// 3. Circular Atmosphere Group workspace icons with unread dot / mention count & active indicator
/// 4. Bottom `+` button opening Create / Enable Channels / Join sheet
///
/// Every interactive control preserves `>= 44×44pt` (`ControlHeight.minHitTarget`).
struct WorkspaceRailView: View {
  @Bindable var store: WorkspaceStore
  let directMessagesUnreadCount: Int
  let onSelectDirectMessages: () -> Void
  let onSelectWorkspace: (String) -> Void
  let onPresentCreateJoinSheet: () -> Void

  @Environment(\.catbirdTheme) private var theme

  private var railWidth: CGFloat {
    #if os(macOS)
      return Space.x5l + Space.md
    #else
      return Space.x5l + Space.sm
    #endif
  }

  var body: some View {
    VStack(spacing: Space.sm) {
      directMessagesItem

      CatbirdHairline(axis: .horizontal, extent: .contentInset(Space.sm))

      ScrollView(.vertical, showsIndicators: false) {
        LazyVStack(spacing: Space.sm) {
          if let placeholder = store.actingGroupPlaceholder,
            !store.workspaces.contains(where: { $0.groupDid == placeholder.groupDid })
          {
            WorkspaceRailAvatarRow(
              railWidth: railWidth,
              displayName: placeholder.displayName,
              handle: placeholder.handle,
              groupDID: placeholder.groupDid,
              isSelected: store.selection == .workspace(placeholder.groupDid),
              unreadCount: 0,
              mentionCount: 0,
              isActingGroup: true,
              accessibilityText: Text(
                "\(placeholder.displayName), channels not enabled yet",
                comment: "Accessibility label for acting group workspace before channels are enabled."
              ),
              identifier: "workspaces.rail.placeholder.\(placeholder.groupDid)",
              onTap: { onSelectWorkspace(placeholder.groupDid) }
            )
          }

          ForEach(store.workspaces, id: \.groupDid) { workspace in
            workspaceRow(workspace)
          }
        }
        .padding(.vertical, Space.xs)
      }

      CatbirdHairline(axis: .horizontal, extent: .contentInset(Space.sm))

      CatbirdIconButton(
        systemImage: "plus",
        label: Text(
          "Create or Join Workspace",
          comment: "Accessibility label for the plus button at the bottom of the workspace rail."
        ),
        size: .md,
        style: .tonal,
        action: onPresentCreateJoinSheet
      )
      .accessibilityIdentifier("workspaces.rail.add")
    }
    .padding(.vertical, Space.sm)
    .frame(width: railWidth)
    .frame(maxHeight: .infinity)
    .background(theme.surface(.grouped))
    .accessibilityElement(children: .contain)
    .accessibilityLabel(Text("Workspaces Rail", comment: "Accessibility label for the workspace switcher rail."))
    .accessibilityIdentifier("workspaces.rail")
  }

  private var isDirectMessagesSelected: Bool {
    store.selection == .directMessages
  }

  private var directMessagesItem: some View {
    ZStack(alignment: .leading) {
      WorkspaceRailSelectionPill(isSelected: isDirectMessagesSelected)

      HStack(spacing: 0) {
        Spacer(minLength: 0)
        CatbirdIconButton(
          systemImage: "bubble.left.and.bubble.right.fill",
          label: directMessagesAccessibilityLabel,
          size: .md,
          style: isDirectMessagesSelected ? .primary : .muted,
          action: onSelectDirectMessages
        )
        .overlay(alignment: .topTrailing) {
          if directMessagesUnreadCount > 0 {
            CatbirdNewCount(count: directMessagesUnreadCount)
              .offset(x: Space.xs, y: -Space.hairline)
              .allowsHitTesting(false)
          }
        }
        .accessibilityAddTraits(isDirectMessagesSelected ? .isSelected : [])
        .accessibilityIdentifier("workspaces.rail.dms")
        Spacer(minLength: 0)
      }
    }
    .frame(width: railWidth, height: ControlHeight.minHitTarget)
  }

  private var directMessagesAccessibilityLabel: Text {
    if directMessagesUnreadCount > 0 {
      return Text(
        "Direct Messages, \(directMessagesUnreadCount) unread",
        comment: "Accessibility label for Direct Messages rail icon with unread count."
      )
    }
    return Text("Direct Messages", comment: "Accessibility label for Direct Messages rail icon.")
  }

  private func workspaceRow(_ workspace: WorkspaceSummary) -> some View {
    let mentions = store.mentionCount(forWorkspace: workspace.groupDid)
    let unread = store.unreadCount(forWorkspace: workspace.groupDid)
    return WorkspaceRailAvatarRow(
      railWidth: railWidth,
      displayName: workspace.displayName,
      handle: workspace.handle,
      groupDID: workspace.groupDid,
      isSelected: store.selection == .workspace(workspace.groupDid),
      unreadCount: unread,
      mentionCount: mentions,
      isActingGroup: store.sessionResolution.actingGroupDID == workspace.groupDid,
      accessibilityText: workspaceAccessibilityLabel(workspace: workspace, unread: unread, mentions: mentions),
      identifier: "workspaces.rail.item.\(workspace.groupDid)",
      onTap: { onSelectWorkspace(workspace.groupDid) }
    )
  }

  private func workspaceAccessibilityLabel(
    workspace: WorkspaceSummary,
    unread: Int,
    mentions: Int
  ) -> Text {
    if mentions > 0 {
      return Text(
        "\(workspace.displayName), \(mentions) mentions",
        comment: "Accessibility label for workspace rail icon with mentions."
      )
    }
    if unread > 0 {
      return Text(
        "\(workspace.displayName), unread messages",
        comment: "Accessibility label for workspace rail icon with unread messages."
      )
    }
    return Text(verbatim: workspace.displayName)
  }
}

private struct WorkspaceRailSelectionPill: View {
  let isSelected: Bool
  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    Capsule(style: .continuous)
      .fill(theme.accentChrome)
      .frame(width: Space.xs, height: isSelected ? Space.xxl : 0)
      .catbirdAnimation(Motion.enter, value: isSelected)
      .accessibilityHidden(true)
  }
}

private struct WorkspaceRailAvatarRow: View {
  let railWidth: CGFloat
  let displayName: String
  let handle: String
  let groupDID: String
  let isSelected: Bool
  let unreadCount: Int
  let mentionCount: Int
  let isActingGroup: Bool
  let accessibilityText: Text
  let identifier: String
  let onTap: () -> Void

  @Environment(\.catbirdTheme) private var theme

  var body: some View {
    ZStack(alignment: .leading) {
      WorkspaceRailSelectionPill(isSelected: isSelected)

      Button(action: onTap) {
        HStack(spacing: 0) {
          Spacer(minLength: 0)
          CatbirdAvatar(
            url: nil,
            displayName: displayName,
            handle: handle,
            size: AvatarSize.md,
            shape: isSelected ? .squircle(.md) : .circle,
            did: groupDID
          )
          .overlay {
            if isSelected {
              Radius.md.shape
                .strokeBorder(theme.accentChrome, lineWidth: Space.hairline)
            }
          }
          Spacer(minLength: 0)
        }
        .frame(width: railWidth, height: ControlHeight.minHitTarget)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .catbirdAnimation(Motion.instant, value: isSelected)
      .accessibilityLabel(accessibilityText)
      .accessibilityAddTraits(isSelected ? .isSelected : [])
      .accessibilityIdentifier(identifier)
      .overlay(alignment: .topTrailing) {
        railBadgeOverlay
          .padding(.trailing, Space.xs)
          .allowsHitTesting(false)
      }
      .overlay(alignment: .bottomTrailing) {
        if isActingGroup {
          CatbirdKindMark(systemImage: "person.2.fill", hue: .pond, size: IconSize.md)
            .padding(.trailing, Space.xs)
            .allowsHitTesting(false)
        }
      }
    }
    .frame(width: railWidth, height: ControlHeight.minHitTarget)
  }

  @ViewBuilder
  private var railBadgeOverlay: some View {
    if mentionCount > 0 {
      CatbirdNewCount(count: mentionCount)
    } else if unreadCount > 0 {
      CatbirdNewDot()
    }
  }
}
