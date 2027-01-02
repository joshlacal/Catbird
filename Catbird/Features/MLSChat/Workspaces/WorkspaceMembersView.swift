import CatbirdMLSCore
import SwiftUI

/// Who belongs to a workspace: people waiting for approval, then everyone in it.
struct WorkspaceMembersView: View {
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme

  @Bindable var store: WorkspaceStore
  let workspace: WorkspaceSummary
  let canManage: Bool

  @State private var model = WorkspaceMembersModel()
  @State private var query = ""
  @State private var removalCandidate: WorkspaceMemberItem?

  var body: some View {
    SettingsForm {
      if let errorText = model.actionError {
        Section {
          CatbirdNotice(
            tone: .danger,
            message: Text(verbatim: errorText),
            onDismiss: { model.actionError = nil }
          )
          .catbirdNoticeRow()
        }
      }

      if canManage, model.canSeeRequests {
        requestsSection
      }

      membersSection
    }
    .navigationTitle(Text("Members", comment: "Navigation title for the workspace member list."))
    .searchable(
      text: $query,
      prompt: Text("Search members", comment: "Search prompt in the workspace member list.")
    )
    .refreshable { await reload() }
    .task(id: workspace.groupDid) { await reload() }
    .confirmationDialog(
      Text("Remove from Workspace?", comment: "Title confirming removal of a workspace member."),
      isPresented: Binding(
        get: { removalCandidate != nil },
        set: { if !$0 { removalCandidate = nil } }
      ),
      titleVisibility: .visible,
      presenting: removalCandidate
    ) { member in
      Button(role: .destructive) {
        Task {
          await model.remove(member, appState: appState, workspace: workspace)
          await store.refreshIfPermitted(appState: appState)
        }
      } label: {
        Text("Remove", comment: "Confirms removing a member from a workspace.")
      }
    } message: { member in
      Text(
        "\(Self.label(handle: member.handle, did: member.did)) loses access to every channel and can ask to join again.",
        comment: "Explains what removing a workspace member does."
      )
    }
    .accessibilityIdentifier("workspaces.members")
  }

  private func reload() async {
    await model.load(appState: appState, workspace: workspace, includeRequests: canManage)
  }

  // MARK: - Requests

  private var requestsSection: some View {
    Section {
      if model.requests.isEmpty {
        Text("No one is waiting.", comment: "Empty state of the workspace join request list.")
          .appFont(AppTextRole.body)
          .foregroundStyle(theme.text(.secondary))
      } else {
        ForEach(model.requests) { request in
          WorkspaceJoinRequestRow(
            request: request,
            isBusy: model.busyDIDs.contains(request.did),
            onApprove: {
              Task {
                await model.approve(request, appState: appState, workspace: workspace)
                await store.refreshIfPermitted(appState: appState)
              }
            },
            onDeny: { Task { await model.deny(request, appState: appState, workspace: workspace) } }
          )
        }
      }
    } header: {
      CatbirdSectionHeader("Asking to Join")
    }
  }

  // MARK: - Members

  @ViewBuilder private var membersSection: some View {
    Section {
      switch model.loadState {
      case .idle, .loading:
        HStack(spacing: Space.md) {
          BirdSpinner(size: AvatarSize.sm)
          Text("Loading members…", comment: "Shown while the workspace member list loads.")
            .appFont(AppTextRole.body)
            .foregroundStyle(theme.text(.secondary))
        }
      case .failed(let message):
        CatbirdNotice(
          tone: .danger,
          message: Text(verbatim: message),
          actionTitle: Text("Try Again", comment: "Retries loading the workspace member list."),
          action: { Task { await reload() } }
        )
        .catbirdNoticeRow()
      case .loaded:
        let shown = model.filteredMembers(matching: query)
        if shown.isEmpty {
          Text("No members match.", comment: "Shown when a member search finds nobody.")
            .appFont(AppTextRole.body)
            .foregroundStyle(theme.text(.secondary))
        } else {
          ForEach(shown) { member in
            memberRow(member)
          }
        }
      }
    } header: {
      CatbirdSectionHeader("In This Workspace")
    }
  }

  private func memberRow(_ member: WorkspaceMemberItem) -> some View {
    let isViewer = member.did == appState.effectiveMLSAppState.userDID
    return WorkspacePersonRow(handle: member.handle, did: member.did) {
      if member.isAdmin {
        CatbirdBadge(Text(verbatim: Self.roleLabel(member.roles)), systemImage: "crown.fill", tone: .accent)
      }
      if model.busyDIDs.contains(member.did) {
        BirdSpinner(size: AvatarSize.xs)
      } else if canManage, !isViewer {
        CatbirdIconButton(
          systemImage: "person.badge.minus",
          label: Text("Remove from Workspace", comment: "Button removing a workspace member."),
          style: .quiet
        ) {
          removalCandidate = member
        }
        .accessibilityIdentifier("workspaces.members.remove.\(member.did)")
      }
    }
    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
      if canManage, !isViewer {
        Button(role: .destructive) {
          removalCandidate = member
        } label: {
          Label {
            Text("Remove", comment: "Swipe action removing a workspace member.")
          } icon: {
            Image(systemName: "person.badge.minus")
          }
        }
      }
    }
    .contextMenu {
      if canManage, !isViewer {
        Button(role: .destructive) {
          removalCandidate = member
        } label: {
          Label {
            Text("Remove from Workspace", comment: "Menu action removing a workspace member.")
          } icon: {
            Image(systemName: "person.badge.minus")
          }
        }
      }
    }
    .accessibilityIdentifier("workspaces.members.row.\(member.did)")
  }

  nonisolated static func label(handle: String?, did: String) -> String {
    if let handle = GroupSessionPresentation.sanitizedHandle(handle) { return "@\(handle)" }
    return did
  }

  nonisolated static func roleLabel(_ roles: [String]) -> String {
    let role = roles.first { WorkspaceAdminRoles.elevated.contains($0) } ?? roles.first ?? WorkspaceAdminRoles.member
    return role.prefix(1).uppercased() + role.dropFirst()
  }
}

/// One person in a workspace list: picture, handle, and whatever the list adds beside them.
struct WorkspacePersonRow<Accessory: View>: View {
  @Environment(\.catbirdTheme) private var theme

  let handle: String?
  let did: String
  var detail: String?
  @ViewBuilder let accessory: Accessory
  @State private var profile = WorkspacePersonProfile()

  var body: some View {
    HStack(spacing: Space.md) {
      CatbirdAvatar(
        url: profile.avatarURL,
        displayName: profile.displayName,
        handle: profile.handle ?? handle,
        size: AvatarSize.md,
        did: did
      )
      VStack(alignment: .leading, spacing: Space.hairline) {
        Text(verbatim: shown.title(did: did))
          .appFont(AppTextRole.body.weight(.semibold))
          .foregroundStyle(theme.text(.primary))
          .lineLimit(1)
          .truncationMode(.middle)
        if let subtitle = shown.subtitle {
          Text(verbatim: subtitle)
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(1)
        }
        if let detail, !detail.isEmpty {
          Text(verbatim: detail)
            .appFont(AppTextRole.footnote)
            .foregroundStyle(theme.text(.secondary))
            .lineLimit(3)
        }
      }
      Spacer(minLength: Space.xs)
      accessory
    }
    .frame(minHeight: ControlHeight.minHitTarget)
    .workspacePersonProfile(did: did, into: $profile)
  }

  private var shown: WorkspacePersonProfile {
    var merged = profile
    if merged.handle == nil { merged.handle = handle }
    return merged
  }
}

private struct WorkspaceJoinRequestRow: View {
  let request: WorkspaceJoinRequestItem
  let isBusy: Bool
  let onApprove: () -> Void
  let onDeny: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: Space.sm) {
      WorkspacePersonRow(handle: request.handle, did: request.did, detail: request.message) {
        EmptyView()
      }
      HStack(spacing: Space.sm) {
        Button(action: onApprove) {
          Text("Approve", comment: "Approves a request to join a workspace.")
        }
        .buttonStyle(.catbird(.primary, size: .sm, fullWidth: true, isLoading: isBusy))
        .accessibilityIdentifier("workspaces.members.approve.\(request.did)")

        Button(action: onDeny) {
          Text("Decline", comment: "Declines a request to join a workspace.")
        }
        .buttonStyle(.catbird(.outline, size: .sm, fullWidth: true))
        .accessibilityIdentifier("workspaces.members.deny.\(request.did)")
      }
      .disabled(isBusy)
    }
    .padding(.vertical, Space.xs)
  }
}
