#if os(macOS)
  import CatbirdMLSCore
  import Foundation
  import Petrel
  import Testing
  @testable import Catbird

  @Suite("MacOSMLSMembershipSheets")
  @MainActor
  struct MacOSMLSMembershipSheetsTests {
    private let convoID = "11111111-1111-4111-8111-111111111111"

    private func makeAppState(userDID: String = "did:plc:alice") async -> AppState {
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      return AppState(userDID: userDID, client: client)
    }

    private func makeRoutingLink(
      url: String = "https://catbird.blue/join#macos-test"
    ) throws -> MLSInviteRoutingLink {
      let info = InviteLinkInfo(
        inviteLinkId: "invite-1",
        conversationId: convoID,
        sequencerDid: "did:web:chat.catbird.blue",
        generation: 0,
        createdSeq: 1,
        createdByDid: "did:plc:alice",
        createdByDeviceId: "device-1",
        inviteKeyId: "key-1",
        mode: .open,
        allowedDids: nil,
        maxUses: nil,
        useCount: 0,
        expiresAt: nil,
        status: "active",
        createdAt: "2026-12-30T00:00:00Z",
        revokedAt: nil,
        revokedByDid: nil,
        replacedByInviteLinkId: nil,
        inviteUrl: url
      )
      return try #require(MLSInviteRoutingLink(info))
    }

    private func makeNoopOperations() -> MLSConversationDetailOperations {
      MLSConversationDetailOperations(
        hasCoordinator: { _ in true },
        historyBackupEnabled: { _, _ in true },
        setHistoryBackupEnabled: { _, _, _ in },
        pendingGroupCreationStatus: { _, _ in nil },
        retryPendingGroupCreation: { _, _ in },
        cancelPendingGroupCreation: { _, _ in },
        reenrollUnregisteredDevice: { _ in },
        getGroupMetadata: { _, _ in MLSGroupMetadataSnapshot(title: "Group", description: "") },
        updateGroupMetadata: { _, _, title, desc in
          MLSGroupMetadataSnapshot(title: title, description: desc)
        },
        listConversations: { _ in [] },
        listMembers: { _, _ in [] },
        listInviteLinks: { _, _ in [] },
        listJoinRequests: { _, _ in [] },
        leaveConversation: { appState, _ in appState.userDID },
        removeGroupMember: { _, _, _ in },
        reloadMLSConversations: { _ in },
        purgeImageCache: { _ in }
      )
    }

    @Test("Invite sheet presentation enforces mutual exclusion and dismissAll clears active sheets")
    func inviteSheetPresentationAndDismissAll() throws {
      let link = try makeRoutingLink()
      let peer = MLSParticipantViewModel(
        id: "did:plc:bob",
        handle: "bob.bsky.social",
        displayName: "Bob",
        avatarURL: nil
      )

      var sheets = MacOSMLSMembershipSheetsState()
      #expect(!sheets.hasActiveSheet)

      sheets.presentSoloDMShare(link)
      #expect(sheets.hasActiveSheet)
      #expect(sheets.soloDMShareLink == link)
      #expect(!sheets.showingAddMembersSheet)
      #expect(!sheets.showingJoinRequestsSheet)
      #expect(sheets.startGroupPrefill == nil)

      sheets.presentAddMembers()
      #expect(sheets.hasActiveSheet)
      #expect(sheets.soloDMShareLink == nil)
      #expect(sheets.showingAddMembersSheet)
      #expect(!sheets.showingJoinRequestsSheet)
      #expect(sheets.startGroupPrefill == nil)

      sheets.presentJoinRequests()
      #expect(sheets.hasActiveSheet)
      #expect(!sheets.showingAddMembersSheet)
      #expect(sheets.showingJoinRequestsSheet)

      sheets.presentStartGroup(with: peer)
      #expect(sheets.hasActiveSheet)
      #expect(!sheets.showingJoinRequestsSheet)
      #expect(sheets.startGroupPrefill?.participants == [peer])

      sheets.dismissAll()
      #expect(!sheets.hasActiveSheet)
      #expect(sheets.soloDMShareLink == nil)
      #expect(!sheets.showingAddMembersSheet)
      #expect(!sheets.showingJoinRequestsSheet)
      #expect(sheets.startGroupPrefill == nil)
    }

    @Test("existingMemberDIDs canonicalizes member DIDs and always includes current user")
    func existingMemberDIDsCanonicalization() {
      let dids = MacOSMLSMembershipSheetsState.existingMemberDIDs(
        memberDIDs: ["did:plc:bob#device-1", "DID:PLC:CAROL"],
        currentUserDID: "did:plc:alice#mac"
      )
      #expect(dids.contains(MLSProfileEnricher.canonicalDID("did:plc:bob#device-1")))
      #expect(dids.contains(MLSProfileEnricher.canonicalDID("DID:PLC:CAROL")))
      #expect(dids.contains(MLSProfileEnricher.canonicalDID("did:plc:alice#mac")))
      #expect(dids.count == 3)
    }

    @Test("Pending creation cancellation opens inspector on error and clears inspector and sheets on success")
    func pendingCreationCancellationUpdatesInspectorAndSheets() async throws {
      var shouldFail = true
      var ops = makeNoopOperations()
      ops.cancelPendingGroupCreation = { _, _ in
        if shouldFail {
          throw MlsError.GroupCreationPending(message: "cancel failed")
        }
      }
      let controller = MLSConversationDetailController(conversationId: convoID, operations: ops)
      let appState = await makeAppState()
      let link = try makeRoutingLink()

      var showingGroupInfo = false
      var sheets = MacOSMLSMembershipSheetsState()
      sheets.presentSoloDMShare(link)

      let failed = await controller.cancelPendingCreation(appState: appState)
      sheets.applyConversationExit(
        succeeded: failed,
        hasError: controller.groupInfoError != nil,
        showingGroupInfo: &showingGroupInfo
      )
      #expect(!failed)
      #expect(controller.groupInfoError != nil)
      #expect(showingGroupInfo)
      #expect(sheets.soloDMShareLink == link)

      shouldFail = false
      let succeeded = await controller.cancelPendingCreation(appState: appState)
      sheets.applyConversationExit(
        succeeded: succeeded,
        hasError: controller.groupInfoError != nil,
        showingGroupInfo: &showingGroupInfo
      )
      #expect(succeeded)
      #expect(controller.groupInfoError == nil)
      #expect(!showingGroupInfo)
      #expect(!sheets.hasActiveSheet)

      showingGroupInfo = false
      sheets.applyConversationExit(
        succeeded: false,
        hasError: false,
        showingGroupInfo: &showingGroupInfo
      )
      #expect(!showingGroupInfo)
    }

    @Test("Inspector visibility rules gate Add Members to admins and Start Group to 1:1 chats")
    func inspectorVisibilityAndDisplayNameRules() {
      let bob = MLSParticipantViewModel(
        id: "did:plc:bob",
        handle: "bob.bsky.social",
        displayName: "  Bob  ",
        avatarURL: nil
      )
      let carol = MLSParticipantViewModel(
        id: "did:plc:carol",
        handle: "carol.bsky.social",
        displayName: nil,
        avatarURL: nil
      )
      let didOnly = MLSParticipantViewModel(
        id: "did:plc:anon",
        handle: "did:plc:anon",
        displayName: "   ",
        avatarURL: nil
      )

      #expect(MacOSMLSConversationInspector.showsAddMembersButton(isInviteLinkAdmin: true))
      #expect(!MacOSMLSConversationInspector.showsAddMembersButton(isInviteLinkAdmin: false))

      #expect(MacOSMLSConversationInspector.startGroupPeer(from: []) == nil)
      #expect(MacOSMLSConversationInspector.startGroupPeer(from: [bob]) == bob)
      #expect(MacOSMLSConversationInspector.startGroupPeer(from: [bob, carol]) == nil)

      #expect(MacOSMLSConversationInspector.memberDisplayName(bob) == "Bob")
      #expect(MacOSMLSConversationInspector.memberDisplayName(carol) == "@carol.bsky.social")
      #expect(MacOSMLSConversationInspector.memberDisplayName(didOnly) == "Someone")
    }
  }
#endif
