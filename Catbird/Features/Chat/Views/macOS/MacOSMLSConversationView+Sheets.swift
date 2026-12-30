#if os(macOS)
  import CatbirdMLSCore
  import SwiftUI

  // MARK: - macOS MLS Membership & Invite Sheets

  struct MacOSMLSMembershipSheetsState {
    var soloDMShareLink: MLSInviteRoutingLink?
    var showingAddMembersSheet = false
    var showingJoinRequestsSheet = false
    var startGroupPrefill: EncryptedGroupPrefill?

    var hasActiveSheet: Bool {
      soloDMShareLink != nil
        || showingAddMembersSheet
        || showingJoinRequestsSheet
        || startGroupPrefill != nil
    }

    mutating func presentSoloDMShare(_ inviteLink: MLSInviteRoutingLink) {
      dismissAll()
      soloDMShareLink = inviteLink
    }

    mutating func presentAddMembers() {
      dismissAll()
      showingAddMembersSheet = true
    }

    mutating func presentJoinRequests() {
      dismissAll()
      showingJoinRequestsSheet = true
    }

    mutating func presentStartGroup(with peer: MLSParticipantViewModel) {
      dismissAll()
      startGroupPrefill = EncryptedGroupPrefill(participants: [peer])
    }

    mutating func dismissAll() {
      soloDMShareLink = nil
      showingAddMembersSheet = false
      showingJoinRequestsSheet = false
      startGroupPrefill = nil
    }

    mutating func applyConversationExit(
      succeeded: Bool,
      hasError: Bool,
      showingGroupInfo: inout Bool
    ) {
      if succeeded {
        showingGroupInfo = false
        dismissAll()
      } else if hasError {
        showingGroupInfo = true
      }
    }

    static func existingMemberDIDs(memberDIDs: [String], currentUserDID: String) -> Set<String> {
      Set(
        memberDIDs.map { MLSProfileEnricher.canonicalDID($0) }
          + [MLSProfileEnricher.canonicalDID(currentUserDID)]
      )
    }
  }

  struct MacOSMLSMembershipSheetsModifier: ViewModifier {
    let conversationId: String
    @Bindable var controller: MLSConversationDetailController
    let appState: AppState
    let sceneContext: SceneNavigationContext
    @Binding var state: MacOSMLSMembershipSheetsState

    private var existingMemberDIDs: Set<String> {
      MacOSMLSMembershipSheetsState.existingMemberDIDs(
        memberDIDs: controller.memberDIDs,
        currentUserDID: appState.userDID
      )
    }

    func body(content: Content) -> some View {
      content
        .sheet(item: $state.soloDMShareLink) { inviteLink in
          soloDMShareSheet(for: inviteLink)
        }
        .sheet(isPresented: $state.showingAddMembersSheet) {
          addMembersSheet
        }
        .sheet(isPresented: $state.showingJoinRequestsSheet) {
          joinRequestsSheet
        }
        .sheet(item: $state.startGroupPrefill) { prefill in
          startGroupSheet(for: prefill)
        }
    }

    private func soloDMShareSheet(for inviteLink: MLSInviteRoutingLink) -> some View {
      MLSSoloSendViaBlueskySheet(
        groupTitle: controller.groupTitle
          ?? String(
            localized: "New Group",
            comment: "Fallback title when sharing solo group invite via Bluesky DM"
          ),
        inviteLink: inviteLink
      )
      .applyAppStateEnvironment(appState)
      .environment(sceneContext)
      .frame(minWidth: 480, minHeight: 540)
    }

    private var addMembersSheet: some View {
      MLSAddGroupMembersSheet(
        conversationId: conversationId,
        groupTitle: controller.groupTitle
          ?? String(
            localized: "Encrypted Group",
            comment: "Fallback title when adding members to an encrypted group"
          ),
        existingMemberDIDs: existingMemberDIDs,
        onMembersUpdated: {
          await controller.refreshMetadata(appState: appState)
          await appState.loadMLSConversations()
        }
      )
      .applyAppStateEnvironment(appState)
      .environment(sceneContext)
      .frame(minWidth: 500, minHeight: 560)
    }

    private var joinRequestsSheet: some View {
      NavigationStack {
        MLSJoinRequestsQueueView(
          conversationId: conversationId,
          requests: $controller.joinRequests,
          onRefresh: {
            await controller.refreshInviteLinksAndRequests(appState: appState)
          }
        )
        .catbirdSheetToolbar(
          cancelTitle: "Done",
          onCancel: { state.showingJoinRequestsSheet = false }
        )
      }
      .applyAppStateEnvironment(appState)
      .environment(sceneContext)
      .frame(minWidth: 480, minHeight: 520)
    }

    private func startGroupSheet(for prefill: EncryptedGroupPrefill) -> some View {
      NewConversationView(initialGroupPrefill: prefill)
        .platformAgeProtected(.groupMessaging)
        .applyAppStateEnvironment(appState)
        .environment(sceneContext)
        .frame(minWidth: 480, minHeight: 540)
    }
  }
#endif
