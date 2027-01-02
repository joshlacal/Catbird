import CatbirdMLSCore
import SwiftUI

/// Admin sheet to add members to an existing encrypted group using ContactSearchList
/// and Smart Split (direct add for eligible contacts + Private Invite Link routing for others).
struct MLSAddGroupMembersSheet: View {
  @Environment(AppState.self) private var appState
  @Environment(\.dismiss) private var dismiss

  let conversationId: String
  let groupTitle: String
  let existingMemberDIDs: Set<String>
  let onMembersUpdated: () async -> Void

  @State private var selectedDIDs: Set<String> = []
  @State private var selectionOrder: [String] = []
  @State private var selectedProfiles: [String: MLSParticipantViewModel] = [:]
  @State private var isAdding = false
  @State private var errorMessage: String?
  @State private var routingPayload: RoutingPayload?
  @State private var addTask: Task<Void, Never>?

  struct RoutingPayload: Identifiable, Hashable, Sendable {
    let id = UUID()
    let inviteLink: MLSInviteRoutingLink
    let directMembers: [MLSParticipantViewModel]
    let scopedRecipients: [MLSParticipantViewModel]
    let excludedAllowIncomingNone: [MLSParticipantViewModel]
    let excludedBlocked: [MLSParticipantViewModel]
  }

  private var newSelectedDIDs: [String] {
    selectionOrder.filter { did in
      selectedDIDs.contains(did)
        && !existingMemberDIDs.contains(MLSProfileEnricher.canonicalDID(did))
        && !existingMemberDIDs.contains(did.lowercased())
    }
  }

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        if let errorMessage {
          CatbirdNotice(tone: .danger, message: Text(verbatim: errorMessage))
            .padding(.horizontal, Space.screenMargin)
            .padding(.vertical, Space.sm)
        }

        ContactSearchList(
          selectionMode: .multi,
          showMLSStatus: true,
          requiresBlueskyMessageability: false,
          allowSmartSplitSelection: true,
          selectedDIDs: $selectedDIDs,
          selectionOrder: $selectionOrder,
          selectedProfiles: $selectedProfiles
        )
      }
      .navigationTitle(
        Text("Add Members", comment: "Navigation bar title for admin Add Members sheet in encrypted group")
      )
      .modifier(AddGroupMembersInlineTitleModifier())
      .catbirdSheetToolbar(
        cancelTitle: "Cancel",
        onCancel: {
          addTask?.cancel()
          addTask = nil
          dismiss()
        },
        confirmTitle: newSelectedDIDs.isEmpty
          ? "Add"
          : "Add (\(newSelectedDIDs.count))",
        confirmDisabled: newSelectedDIDs.isEmpty || isAdding,
        onConfirm: {
          addTask?.cancel()
          addTask = Task { await addSelectedMembers() }
        }
      )
      .onDisappear {
        addTask?.cancel()
        addTask = nil
      }
      .navigationDestination(item: $routingPayload) { payload in
        MLSInviteRoutingSheet(
          groupTitle: groupTitle,
          inviteLink: payload.inviteLink,
          directMembers: payload.directMembers,
          recipients: payload.scopedRecipients,
          excludedAllowIncomingNone: payload.excludedAllowIncomingNone,
          excludedBlocked: payload.excludedBlocked,
          embeddedInNavigationStack: true,
          openGroupButtonTitle: String(
            localized: "Done",
            comment: "Finishes invite routing after adding members to a group"
          ),
          onOpenGroup: {
            routingPayload = nil
            dismiss()
          }
        )
        .applyAppStateEnvironment(appState)
      }
    }
    .catbirdSheetChrome(detents: [.large])
  }
}

extension MLSAddGroupMembersSheet {
  struct SplitAddContext: Sendable {
    let conversationId: String
    let groupTitle: String
    let inviterHandle: String?
    let selectedProfiles: [String: MLSParticipantViewModel]
  }

  struct SplitAddOperations {
    let addGroupMembers: @MainActor (String, [String]) async throws -> Void
    let createInviteLink: @MainActor (CreateInviteLinkInput) async throws -> InviteLinkInfo
    let onMembersUpdated: @MainActor () async -> Void
  }

  enum SplitAddOutcome: Equatable, Sendable {
    case cancelled
    case dismissed
    case routing(RoutingPayload)
    case error(String)
  }

  @MainActor
  private func addSelectedMembers() async {
    guard !Task.isCancelled else { return }
    let candidateDIDs = newSelectedDIDs
    guard !candidateDIDs.isEmpty, !isAdding else { return }
    guard let coordinator = appState.mlsCoordinator else {
      errorMessage = String(
        localized: "Encrypted chat isn’t ready right now. Try again.",
        comment: "Error when MLS coordinator is unavailable while adding group members"
      )
      return
    }

    isAdding = true
    errorMessage = nil
    defer { isAdding = false }

    if let refusal = await workspaceMembershipRefusal(for: candidateDIDs) {
      errorMessage = refusal
      return
    }
    guard !Task.isCancelled else { return }

    let split = await MLSGroupInviteEligibilityResolver.resolve(
      dids: candidateDIDs,
      viewerDID: appState.userDID,
      client: appState.atProtoClient
    )
    guard !Task.isCancelled else { return }

    let context = SplitAddContext(
      conversationId: conversationId,
      groupTitle: groupTitle,
      inviterHandle: appState.currentUserProfile?.handle.description,
      selectedProfiles: selectedProfiles
    )
    let operations = SplitAddOperations(
      addGroupMembers: { convoId, dids in
        _ = try await coordinator.addGroupMembers(conversationId: convoId, memberDids: dids)
      },
      createInviteLink: { input in
        try await coordinator.createInviteLink(input)
      },
      onMembersUpdated: {
        await onMembersUpdated()
      }
    )
    let outcome = await Self.executeSplitAdd(split, context: context, operations: operations)
    guard !Task.isCancelled else { return }
    applySplitAddOutcome(outcome)
  }

  /// A channel only takes people who are in its workspace. Anyone else would be removed again
  /// the next time the channel is checked against the workspace, so say so before adding.
  @MainActor
  private func workspaceMembershipRefusal(for candidateDIDs: [String]) async -> String? {
    guard let workspace = appState.workspaceStore.workspace(owningConversation: conversationId) else { return nil }
    guard
      let members = try? await WorkspaceOperations.liveListWorkspaceMembers(appState: appState, workspace: workspace)
    else {
      return String(
        localized: "Couldn't check who is in \(workspace.displayName). Try again.",
        comment: "Error when the workspace member list can't be loaded before adding to a channel."
      )
    }
    let outsiders = Self.outsiders(candidateDIDs, workspaceMemberDIDs: members.map(\.did))
    guard !outsiders.isEmpty else { return nil }
    let names = outsiders.map { did in
      selectedProfiles[did].map { "@\($0.handle)" } ?? did
    }
    return String(
      localized:
        "\(names.formatted(.list(type: .and))) must join \(workspace.displayName) before being added to its channels.",
      comment: "Error when adding someone to a channel who is not in the workspace."
    )
  }

  nonisolated static func outsiders(_ candidateDIDs: [String], workspaceMemberDIDs: [String]) -> [String] {
    let inside = Set(workspaceMemberDIDs.map { MLSProfileEnricher.canonicalDID($0) })
    return candidateDIDs.filter { !inside.contains(MLSProfileEnricher.canonicalDID($0)) }
  }

  @MainActor
  private func applySplitAddOutcome(_ outcome: SplitAddOutcome) {
    switch outcome {
    case .cancelled:
      break
    case .dismissed:
      dismiss()
    case .routing(let payload):
      routingPayload = payload
    case .error(let message):
      errorMessage = message
    }
  }

  @MainActor
  static func executeSplitAdd(
    _ split: MLSGroupSmartSplitResult,
    context: SplitAddContext,
    operations: SplitAddOperations
  ) async -> SplitAddOutcome {
    guard !Task.isCancelled else { return .cancelled }

    let directDIDs = split.directNativeInvite
    let scopedDIDs = split.scopedInviteLink
    if let directOutcome = await performDirectAddAndRefresh(
      directDIDs: directDIDs,
      conversationId: context.conversationId,
      operations: operations
    ) {
      return directOutcome
    }

    if !scopedDIDs.isEmpty {
      guard !Task.isCancelled else { return .cancelled }
      return await createScopedInviteRouting(split, context: context, operations: operations)
    }

    if directDIDs.isEmpty {
      guard !Task.isCancelled else { return .cancelled }
      return .error(
        String(
          localized: "None of the selected people can be added because of their privacy or block settings.",
          comment: "Error when Smart Split excludes every selected contact while adding members"
        )
      )
    }

    guard !Task.isCancelled else { return .cancelled }
    return .dismissed
  }

  @MainActor
  private static func performDirectAddAndRefresh(
    directDIDs: [String],
    conversationId: String,
    operations: SplitAddOperations
  ) async -> SplitAddOutcome? {
    guard !directDIDs.isEmpty else { return nil }
    do {
      try await operations.addGroupMembers(conversationId, directDIDs)
    } catch {
      guard !(error is CancellationError), !Task.isCancelled else { return .cancelled }
      return .error(ChatFailureMessage.text(for: error, context: .addMembers))
    }
    guard !Task.isCancelled else { return .cancelled }
    await operations.onMembersUpdated()
    guard !Task.isCancelled else { return .cancelled }
    return nil
  }

  @MainActor
  static func createScopedInviteRouting(
    _ split: MLSGroupSmartSplitResult,
    context: SplitAddContext,
    operations: SplitAddOperations
  ) async -> SplitAddOutcome {
    guard !Task.isCancelled else { return .cancelled }
    let sortedScoped = split.scopedInviteLink.sorted()
    let effectiveTitle =
      context.groupTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      ? String(localized: "Encrypted Group", comment: "Fallback group name for scoped invite link")
      : context.groupTitle
    do {
      let link = try await operations.createInviteLink(
        CreateInviteLinkInput(
          conversationId: context.conversationId,
          mode: .open,
          allowedDids: sortedScoped,
          maxUses: UInt32(sortedScoped.count),
          expiresAt: MLSInviteLinkDefaults.defaultScopedLinkExpiry(),
          replaceInviteLinkId: nil,
          previewTitle: effectiveTitle,
          previewDescription: nil,
          inviterHandle: context.inviterHandle
        )
      )
      guard !Task.isCancelled else { return .cancelled }
      await operations.onMembersUpdated()
      guard !Task.isCancelled else { return .cancelled }
      guard let routingLink = MLSInviteRoutingLink(link) else { return .dismissed }
      let payload = RoutingPayload(
        inviteLink: routingLink,
        directMembers: split.directNativeInvite.compactMap { context.selectedProfiles[$0] },
        scopedRecipients: split.scopedInviteLink.compactMap { context.selectedProfiles[$0] },
        excludedAllowIncomingNone: split.excludedAllowIncomingNone.compactMap { context.selectedProfiles[$0] },
        excludedBlocked: split.excludedBlocked.compactMap { context.selectedProfiles[$0] }
      )
      return .routing(payload)
    } catch {
      guard !(error is CancellationError), !Task.isCancelled else { return .cancelled }
      return .error(ChatFailureMessage.text(for: error, context: .addMembers))
    }
  }
}

private struct AddGroupMembersInlineTitleModifier: ViewModifier {
  func body(content: Content) -> some View {
    #if os(iOS)
      content.navigationBarTitleDisplayMode(.inline)
    #else
      content
    #endif
  }
}
