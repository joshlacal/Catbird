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

  private struct RoutingPayload: Identifiable, Hashable {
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
  @MainActor
  private func addSelectedMembers() async {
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

    let split = await MLSGroupInviteEligibilityResolver.resolve(
      dids: candidateDIDs,
      viewerDID: appState.userDID,
      client: appState.atProtoClient
    )
    guard !Task.isCancelled else { return }
    await executeSplitAdd(split, using: coordinator)
  }

  @MainActor
  private func executeSplitAdd(
    _ split: MLSGroupSmartSplitResult,
    using coordinator: MLSClientCoordinator
  ) async {
    let directDIDs = split.directNativeInvite
    let scopedDIDs = split.scopedInviteLink
    if !directDIDs.isEmpty {
      do {
        _ = try await coordinator.addGroupMembers(
          conversationId: conversationId,
          memberDids: directDIDs
        )
        await onMembersUpdated()
      } catch {
        errorMessage = ChatFailureMessage.text(for: error, context: .addMembers)
        return
      }
    }

    if !scopedDIDs.isEmpty {
      if await createScopedInviteRouting(split, using: coordinator) {
        return
      }
      if errorMessage != nil { return }
    }

    if directDIDs.isEmpty && scopedDIDs.isEmpty {
      errorMessage = String(
        localized: "None of the selected people can be added because of their privacy or block settings.",
        comment: "Error when Smart Split excludes every selected contact while adding members"
      )
      return
    }

    dismiss()
  }

  @MainActor
  private func createScopedInviteRouting(
    _ split: MLSGroupSmartSplitResult,
    using coordinator: MLSClientCoordinator
  ) async -> Bool {
    let sortedScoped = split.scopedInviteLink.sorted()
    let effectiveTitle =
      groupTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      ? String(localized: "Encrypted Group", comment: "Fallback group name for scoped invite link")
      : groupTitle
    do {
      let link = try await coordinator.createInviteLink(
        CreateInviteLinkInput(
          conversationId: conversationId,
          mode: .open,
          allowedDids: sortedScoped,
          maxUses: UInt32(sortedScoped.count),
          expiresAt: MLSInviteLinkDefaults.defaultScopedLinkExpiry(),
          replaceInviteLinkId: nil,
          previewTitle: effectiveTitle,
          previewDescription: nil,
          inviterHandle: appState.currentUserProfile?.handle.description
        )
      )
      await onMembersUpdated()
      guard let routingLink = MLSInviteRoutingLink(link) else { return false }
      routingPayload = RoutingPayload(
        inviteLink: routingLink,
        directMembers: split.directNativeInvite.compactMap { selectedProfiles[$0] },
        scopedRecipients: split.scopedInviteLink.compactMap { selectedProfiles[$0] },
        excludedAllowIncomingNone: split.excludedAllowIncomingNone.compactMap { selectedProfiles[$0] },
        excludedBlocked: split.excludedBlocked.compactMap { selectedProfiles[$0] }
      )
      return true
    } catch {
      errorMessage = ChatFailureMessage.text(for: error, context: .addMembers)
      return false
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
