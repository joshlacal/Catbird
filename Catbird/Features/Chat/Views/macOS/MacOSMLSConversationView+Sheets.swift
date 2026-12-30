#if os(macOS)
  import CatbirdMLSCore
  import SwiftUI

  // MARK: - macOS MLS Membership & Invite Sheets

  struct MacOSMLSMembershipSheetsState {
    var soloDMShareLink: MLSInviteRoutingLink?
    var showingAddMembersSheet = false
    var showingJoinRequestsSheet = false
    var startGroupPrefill: EncryptedGroupPrefill?
  }

  struct MacOSMLSMembershipSheetsModifier: ViewModifier {
    let conversationId: String
    @Bindable var controller: MLSConversationDetailController
    let appState: AppState
    let sceneContext: SceneNavigationContext
    @Binding var state: MacOSMLSMembershipSheetsState

    private var existingMemberDIDs: Set<String> {
      Set(
        controller.memberDIDs.map { MLSProfileEnricher.canonicalDID($0) }
          + [MLSProfileEnricher.canonicalDID(appState.userDID)]
      )
    }

    func body(content: Content) -> some View {
      content
        .sheet(item: $state.soloDMShareLink) { inviteLink in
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
        .sheet(isPresented: $state.showingAddMembersSheet) {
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
        .sheet(isPresented: $state.showingJoinRequestsSheet) {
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
        .sheet(item: $state.startGroupPrefill) { prefill in
          NewConversationView(initialGroupPrefill: prefill)
            .platformAgeProtected(.groupMessaging)
            .applyAppStateEnvironment(appState)
            .environment(sceneContext)
            .frame(minWidth: 480, minHeight: 540)
        }
    }
  }
#endif
