import CatbirdMLSCore
import Foundation
import Petrel
import SwiftUI
import Testing
@testable import Catbird

@Suite("MLSConversationDetailController")
@MainActor
struct MLSConversationDetailControllerTests {
  private let convoID = "11111111-1111-4111-8111-111111111111"

  private func makeAppState(userDID: String = "did:plc:alice") async -> AppState {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    return AppState(userDID: userDID, client: client)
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
      listConversations: { _ in
        [
          MLSConversationRowSnapshot(
            conversationId: "11111111-1111-4111-8111-111111111111",
            title: "Group",
            spaceUri: nil
          )
        ]
      },
      listMembers: { _, _ in [] },
      listInviteLinks: { _, _ in [] },
      listJoinRequests: { _, _ in [] },
      leaveConversation: { appState, _ in appState.userDID },
      removeGroupMember: { _, _, _ in },
      reloadMLSConversations: { _ in },
      purgeImageCache: { _ in }
    )
  }

  @Test("nonSelfParticipants merges memberDIDs and excludes current user")
  func nonSelfParticipantsMergesMembersAndExcludesSelf() {
    let controller = MLSConversationDetailController(
      conversationId: convoID,
      operations: makeNoopOperations()
    )
    controller.memberDIDs = [
      "did:plc:alice",
      "did:plc:bob",
      "did:plc:carol",
      "did:plc:bob"
    ]

    let dids = controller.nonSelfParticipantDIDs(currentUserDID: "did:plc:alice")
    #expect(dids == ["did:plc:bob", "did:plc:carol"])
    #expect(controller.isGroup(currentUserDID: "did:plc:alice"))
  }

  @Test("Retry pending creation re-enrolls unregistered device and refreshes metadata on success")
  func retryPendingCreationReenrollsAndRefreshesMetadata() async {
    var didReenroll = false
    var didRetry = false
    var didReload = false
    var ops = makeNoopOperations()
    ops.reenrollUnregisteredDevice = { _ in didReenroll = true }
    ops.retryPendingGroupCreation = { _, _ in didRetry = true }
    ops.getGroupMetadata = { _, _ in
      MLSGroupMetadataSnapshot(title: "Synced Group", description: "Ready")
    }
    ops.listMembers = { _, _ in ["did:plc:alice", "did:plc:bob"] }
    ops.reloadMLSConversations = { _ in didReload = true }

    let controller = MLSConversationDetailController(conversationId: convoID, operations: ops)
    controller.pendingCreationStatus = PendingGroupCreationStatus(
      conversationId: convoID,
      state: .pendingRetry,
      retryAtMs: nil,
      lastErrorCode: "DeviceNotRegistered",
      lastServerRefusal: "401 DeviceNotRegistered"
    )
    controller.groupInfoError = "Stale error"
    let appState = await makeAppState()

    await controller.retryPendingCreation(appState: appState)

    #expect(didReenroll)
    #expect(didRetry)
    #expect(didReload)
    #expect(controller.groupInfoError == nil)
    #expect(controller.pendingCreationStatus == nil)
    #expect(controller.groupTitle == "Synced Group")
    #expect(controller.memberDIDs == ["did:plc:alice", "did:plc:bob"])
    #expect(!controller.isMutatingPendingCreation)
  }

  @Test("Retry pending creation surfaces plain-language error without swallowing failures")
  func retryPendingCreationSurfacesError() async {
    let refreshedPending = PendingGroupCreationStatus(
      conversationId: convoID,
      state: .needsUserAction,
      retryAtMs: nil,
      lastErrorCode: "CreationStateUnverified",
      lastServerRefusal: "503 CapacityUnavailable"
    )
    var ops = makeNoopOperations()
    ops.retryPendingGroupCreation = { _, _ in
      throw MlsError.GroupCreationPending(message: "group creation pending")
    }
    ops.pendingGroupCreationStatus = { _, _ in refreshedPending }

    let controller = MLSConversationDetailController(conversationId: convoID, operations: ops)
    let appState = await makeAppState()

    await controller.retryPendingCreation(appState: appState)

    #expect(controller.pendingCreationStatus == refreshedPending)
    #expect(controller.groupInfoError != nil)
    #expect(controller.groupInfoError?.contains("CapacityUnavailable") == false)
    #expect(!controller.isMutatingPendingCreation)
  }

  @Test("Cancel pending creation posts MLSConversationLeft on success and surfaces error on failure")
  func cancelPendingCreationSuccessAndFailure() async {
    let center = NotificationCenter()
    var postedID: String?
    let token = center.addObserver(
      forName: Notification.Name("MLSConversationLeft"),
      object: nil,
      queue: nil
    ) { note in
      postedID = note.object as? String
    }
    defer { center.removeObserver(token) }

    var shouldFail = true
    var didReload = false
    var ops = makeNoopOperations()
    ops.cancelPendingGroupCreation = { _, _ in
      if shouldFail {
        throw MlsError.GroupCreationPending(message: "cancel failed")
      }
    }
    ops.reloadMLSConversations = { _ in didReload = true }

    let controller = MLSConversationDetailController(
      conversationId: convoID,
      operations: ops,
      notificationCenter: center
    )
    let appState = await makeAppState()

    let failedResult = await controller.cancelPendingCreation(appState: appState)
    #expect(!failedResult)
    #expect(controller.groupInfoError != nil)
    #expect(postedID == nil)

    shouldFail = false
    let succeededResult = await controller.cancelPendingCreation(appState: appState)
    #expect(succeededResult)
    #expect(controller.groupInfoError == nil)
    #expect(didReload)
    #expect(postedID == convoID)
  }

  @Test("toggleMute persists in MLSConversationMuteStore and triggers reload")
  func toggleMutePersistsAndReloads() async throws {
    let suiteName = "MLSConversationDetailControllerTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }

    var reloadCount = 0
    var ops = makeNoopOperations()
    ops.reloadMLSConversations = { _ in reloadCount += 1 }

    let controller = MLSConversationDetailController(
      conversationId: convoID,
      operations: ops,
      userDefaults: defaults
    )
    let appState = await makeAppState()

    #expect(!controller.isMuted)
    controller.toggleMute(appState: appState)
    #expect(controller.isMuted)
    #expect(
      MLSConversationMuteStore.isMuted(
        accountDID: appState.userDID,
        conversationID: convoID,
        in: defaults
      )
    )

    try await Task.sleep(for: .milliseconds(30))
    #expect(reloadCount == 1)

    controller.toggleMute(appState: appState)
    #expect(!controller.isMuted)
    #expect(
      !MLSConversationMuteStore.isMuted(
        accountDID: appState.userDID,
        conversationID: convoID,
        in: defaults
      )
    )
  }

  @Test("MLSActiveConversationTracker updates across appear, tab switch, scene phase, and disappear")
  func activeConversationTrackerLifecycle() async {
    let tracker = MLSActiveConversationTracker()
    let controller = MLSConversationDetailController(
      conversationId: convoID,
      operations: makeNoopOperations(),
      activeTracker: tracker
    )
    let appState = await makeAppState()

    controller.handleOnAppear(isChatTabActive: true)
    #expect(tracker.isActive(convoID))

    controller.handleChatTabActiveChange(false)
    #expect(!tracker.isActive(convoID))

    controller.handleChatTabActiveChange(true)
    #expect(tracker.isActive(convoID))

    controller.handleScenePhaseChange(.background, isChatTabActive: true, appState: appState)
    #expect(!tracker.isActive(convoID))

    controller.handleScenePhaseChange(.active, isChatTabActive: true, appState: appState)
    #expect(tracker.isActive(convoID))

    controller.handleOnDisappear()
    #expect(!tracker.isActive(convoID))
  }

  @Test("Coordinator change events refresh matching conversation metadata")
  func coordinatorChangeEventsRefreshMatchingConversation() async throws {
    var metadataRefreshCount = 0
    var ops = makeNoopOperations()
    ops.getGroupMetadata = { _, _ in
      metadataRefreshCount += 1
      return MLSGroupMetadataSnapshot(title: "Updated", description: "")
    }

    let controller = MLSConversationDetailController(conversationId: convoID, operations: ops)
    let appState = await makeAppState()

    controller.handleCoordinatorChangeEvent(
      .messagesUpdated(conversationId: "22222222-2222-4222-8222-222222222222"),
      appState: appState
    )
    try await Task.sleep(for: .milliseconds(30))
    #expect(metadataRefreshCount == 0)

    controller.handleCoordinatorChangeEvent(
      .messagesUpdated(conversationId: convoID),
      appState: appState
    )
    try await Task.sleep(for: .milliseconds(40))
    #expect(metadataRefreshCount == 1)
    #expect(controller.groupTitle == "Updated")
  }

  @Test("deleteForMePrompt reflects historyBackupEnabled and leaveConversationPrompt exposes canonical copy")
  func canonicalDeleteAndLeavePrompts() {
    let controller = MLSConversationDetailController(
      conversationId: convoID,
      operations: makeNoopOperations()
    )

    controller.historyBackupEnabled = false
    let deviceOnlyPrompt = controller.deleteForMePrompt
    #expect(deviceOnlyPrompt.title == "Delete for Me?")
    #expect(deviceOnlyPrompt.message.contains("this device"))
    #expect(deviceOnlyPrompt.confirmButtonTitle == "Delete")
    #expect(deviceOnlyPrompt.cancelButtonTitle == "Cancel")

    controller.historyBackupEnabled = true
    let allDevicesPrompt = controller.deleteForMePrompt
    #expect(allDevicesPrompt.title == "Delete for Me?")
    #expect(allDevicesPrompt.message.contains("all your devices"))

    controller.historyBackupEnabled = nil
    #expect(controller.deleteForMePrompt == allDevicesPrompt)

    let leavePrompt = controller.leaveConversationPrompt
    #expect(leavePrompt.title == "Leave Encrypted Conversation?")
    #expect(leavePrompt.message.contains("stop receiving new encrypted messages"))
    #expect(leavePrompt.confirmButtonTitle == "Leave")
    #expect(leavePrompt.cancelButtonTitle == "Cancel")
  }
}
