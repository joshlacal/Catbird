import CatbirdMLSCore
import Foundation
import Testing
@testable import Catbird

@Suite("MLSConversationListController")
@MainActor
struct MLSConversationListControllerTests {
  private let accountA = "did:plc:accountaaaaaaaaaaaaaaaaaa"
  private let accountB = "did:plc:accountbbbbbbbbbbbbbbbbbb"
  private let peerDID = "did:plc:peercccccccccccccccccccc"

  private let convoID1 = "550e8400-e29b-41d4-a716-446655440000"
  private let convoID2 = "6ba7b810-9dad-41d1-80b4-00c04fd430c8"
  private let convoID3 = "7c9e6679-7425-40de-944b-e07fc1f90ae7"

  private let groupID1 = Data([0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff])
  private let groupID2 = Data([0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff, 0x00])
  private let groupID3 = Data([0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff, 0x00, 0x11])

  private enum StubError: Error {
    case leaveFailed
  }

  private final class NotificationRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(id: String, userDID: String?)] = []

    func record(id: String, userDID: String? = nil) {
      lock.lock()
      entries.append((id, userDID))
      lock.unlock()
    }

    var all: [(id: String, userDID: String?)] {
      lock.lock()
      defer { lock.unlock() }
      return entries
    }

    var ids: [String] {
      all.map(\.id)
    }
  }

  private func freshDefaults(prefix: String = "MLSConversationListControllerTests") -> UserDefaults {
    let suiteName = "\(prefix).\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    return defaults
  }

  private func makeConversation(
    id: String,
    groupID: Data,
    userDID: String? = nil,
    unreadCount: Int = 0,
    requestState: MLSRequestState = .none,
    mutedUntil: Date? = nil,
    updatedAt: Date = Date(timeIntervalSince1970: 1_730_000_000)
  ) -> MLSConversationModel {
    MLSConversationModel(
      conversationID: id,
      currentUserDID: userDID ?? accountA,
      groupID: groupID,
      epoch: 1,
      generation: 1,
      createdAt: updatedAt,
      updatedAt: updatedAt,
      lastMessageAt: updatedAt,
      unreadCount: unreadCount,
      requestState: requestState,
      mutedUntil: mutedUntil
    )
  }

  private func makeDependencies(
    userDID: @escaping @MainActor () -> String,
    isAllowed: @escaping @MainActor () -> Bool = { true },
    needsInit: @escaping @MainActor () -> Bool = { false },
    initializeMLS: @escaping @MainActor () async throws -> Void = {},
    fetchConversations: @escaping @MainActor (_ userDID: String, _ limit: UInt32) async throws -> MLSConversationListController.ConversationBatch?,
    listMessages: @escaping @MainActor (_ conversationID: String, _ beforeSeq: Int64?, _ limit: UInt32) async throws -> [MLSMessageRow] = { _, _, _ in [] },
    listMembers: @escaping @MainActor (_ conversationID: String) async throws -> [String] = { _ in [] },
    updateMLSUnreadCount: @escaping @MainActor () -> Void = {},
    notifyListChanged: @escaping @MainActor () -> Void = {},
    leaveConversation: @escaping @MainActor (_ conversationID: String) async throws -> String? = { _ in nil },
    purgeImageCache: @escaping @MainActor (_ accountDID: String) async -> Void = { _ in },
    muteDefaults: UserDefaults? = nil,
    spacesDefaults: UserDefaults? = nil,
    notificationCenter: NotificationCenter = NotificationCenter()
  ) -> MLSConversationListController.Dependencies {
    MLSConversationListController.Dependencies(
      currentUserDID: userDID,
      isMLSRuntimeAllowed: isAllowed,
      needsMLSInitialization: needsInit,
      initializeMLS: initializeMLS,
      reloadMLSConversations: {},
      reloadMLSConversationsIfStale: { _ in },
      updateMLSUnreadCount: updateMLSUnreadCount,
      notifyConversationListChanged: notifyListChanged,
      observeConversationListChanges: { _ in },
      fetchConversations: fetchConversations,
      listMessages: listMessages,
      listMembers: listMembers,
      fetchLatestSequence: { _ in nil },
      markConversationRead: { _, _ in },
      leaveConversation: leaveConversation,
      purgeImageCache: purgeImageCache,
      listIdentityRecords: { nil },
      getCachedProfiles: { _ in [:] },
      didsNeedingRefresh: { _ in [] },
      ensureProfiles: { _, _ in [:] },
      muteDefaults: muteDefaults ?? freshDefaults(prefix: "MLSMute"),
      spacesNoticeDefaults: spacesDefaults ?? freshDefaults(prefix: "MLSSpaces"),
      notificationCenter: notificationCenter,
      pollingInterval: .seconds(120)
    )
  }

  // MARK: - Pending Request Filtering

  @Test("Excludes pendingInbound MLS conversations while keeping accepted and pendingOutbound rows")
  func excludesPendingInboundConversations() async {
    let accepted = makeConversation(id: convoID1, groupID: groupID1, requestState: .none)
    let pendingInbound = makeConversation(id: convoID2, groupID: groupID2, requestState: .pendingInbound)
    let pendingOutbound = makeConversation(id: convoID3, groupID: groupID3, requestState: .pendingOutbound)

    let deps = makeDependencies(
      userDID: { accountA },
      fetchConversations: { _, _ in
        .init(conversations: [accepted, pendingInbound, pendingOutbound])
      }
    )
    let controller = MLSConversationListController(dependencies: deps)

    await controller.loadConversations()

    let loadedIDs = Set(controller.mlsState.conversations.map(\.conversationID))
    #expect(loadedIDs == Set([convoID1, convoID3]))
    #expect(!loadedIDs.contains(convoID2))
  }

  // MARK: - Non-Canonical Row Exclusion

  @Test("Excludes non-canonical and raw-only rows while healthy canonical rows survive")
  func excludesNonCanonicalRows() async {
    let healthy = makeConversation(id: convoID1, groupID: groupID1)
    let rawOnlyGroupHex = groupID2.hexEncodedString()
    let rawOnlyRow = makeConversation(id: rawOnlyGroupHex, groupID: groupID2)
    let uppercaseMalformedRow = makeConversation(id: convoID3.uppercased(), groupID: groupID3)

    let deps = makeDependencies(
      userDID: { accountA },
      fetchConversations: { _, _ in
        .init(conversations: [healthy, rawOnlyRow, uppercaseMalformedRow])
      }
    )
    let controller = MLSConversationListController(dependencies: deps)

    await controller.loadConversations()

    #expect(controller.mlsState.conversations.map(\.conversationID) == [convoID1])
  }

  @Test("Fails closed when identity rows are ambiguous")
  func failsClosedOnAmbiguousIdentityRows() async {
    let conflicting1 = makeConversation(id: convoID1, groupID: groupID1)
    let conflicting2 = makeConversation(id: convoID2, groupID: groupID1)

    let deps = makeDependencies(
      userDID: { accountA },
      fetchConversations: { _, _ in
        .init(conversations: [conflicting1, conflicting2])
      }
    )
    let controller = MLSConversationListController(dependencies: deps)

    await controller.loadConversations()

    #expect(controller.mlsState.conversations.isEmpty)
  }

  // MARK: - Account Switch Cancellation & Guards

  @Test("Drops MLS load before hydration when account switches during fetch")
  func dropsLoadBeforeHydrationOnAccountSwitch() async {
    var activeDID = accountA
    var listMessagesCalls = 0
    let convo = makeConversation(id: convoID1, groupID: groupID1)

    let deps = makeDependencies(
      userDID: { activeDID },
      fetchConversations: { _, _ in
        activeDID = self.accountB
        return .init(conversations: [convo])
      },
      listMessages: { _, _, _ in
        listMessagesCalls += 1
        return []
      }
    )
    let controller = MLSConversationListController(dependencies: deps)

    await controller.loadConversations()

    #expect(listMessagesCalls == 0)
    #expect(controller.mlsState.conversations.isEmpty)
  }

  @Test("Drops hydrated MLS results when account switches mid-hydration")
  func dropsHydratedResultsOnAccountSwitch() async {
    var activeDID = accountA
    let convo = makeConversation(id: convoID1, groupID: groupID1)

    let deps = makeDependencies(
      userDID: { activeDID },
      fetchConversations: { _, _ in
        .init(conversations: [convo])
      },
      listMessages: { _, _, _ in
        activeDID = self.accountB
        return []
      }
    )
    let controller = MLSConversationListController(dependencies: deps)

    await controller.loadConversations()

    #expect(controller.mlsState.conversations.isEmpty)
  }

  @Test("Guards leave against account switches so stale account neither mutates state nor updates badge")
  func leaveGuardsAgainstAccountSwitch() async {
    var activeDID = accountA
    var unreadUpdates = 0
    let center = NotificationCenter()
    let recorder = NotificationRecorder()
    let token = center.addObserver(
      forName: Notification.Name("MLSConversationLeft"),
      object: nil,
      queue: nil
    ) { note in
      if let id = note.object as? String {
        recorder.record(id: id)
      }
    }
    defer { center.removeObserver(token) }

    let convo = makeConversation(id: convoID1, groupID: groupID1)
    let deps = makeDependencies(
      userDID: { activeDID },
      fetchConversations: { _, _ in .init(conversations: [convo]) },
      updateMLSUnreadCount: { unreadUpdates += 1 },
      leaveConversation: { _ in
        activeDID = self.accountB
        return self.accountA
      },
      notificationCenter: center
    )
    let controller = MLSConversationListController(dependencies: deps)
    await controller.loadConversations()
    #expect(controller.mlsState.conversations.count == 1)

    let didLeave = await controller.leave(convo)

    #expect(!didLeave)
    #expect(unreadUpdates == 0)
    #expect(recorder.ids.isEmpty)
  }

  @Test("Guards deleteForMe against mismatched targetDID")
  func deleteForMeGuardsAgainstAccountSwitch() async {
    let activeDID = accountB
    var unreadUpdates = 0
    let muteDefaults = freshDefaults(prefix: "MLSDeleteGuard")
    let convo = makeConversation(id: convoID1, groupID: groupID1, userDID: accountA)

    let deps = makeDependencies(
      userDID: { activeDID },
      fetchConversations: { _, _ in .init(conversations: [convo]) },
      updateMLSUnreadCount: { unreadUpdates += 1 },
      muteDefaults: muteDefaults
    )
    let controller = MLSConversationListController(dependencies: deps)
    await controller.loadConversations()

    let didDelete = controller.deleteForMe(convo, targetDID: accountA)

    #expect(!didDelete)
    #expect(unreadUpdates == 0)
    #expect(!MLSDeletedForMe(accountDID: accountA, defaults: muteDefaults).isHidden(convoID1, latestMessageAt: nil))
  }

  // MARK: - Mute Persistence & Badge Refresh

  @Test("toggleMute persists via MLSConversationMuteStore, refreshes unread badge, and updates hydrated mute state")
  func toggleMutePersistsAndUpdatesUnreadBadge() async {
    let muteDefaults = freshDefaults(prefix: "MLSMuteToggle")
    var unreadUpdates = 0
    var listChangedNotifications = 0
    let convo = makeConversation(id: convoID1, groupID: groupID1, unreadCount: 3)

    let deps = makeDependencies(
      userDID: { accountA },
      fetchConversations: { _, _ in .init(conversations: [convo]) },
      updateMLSUnreadCount: { unreadUpdates += 1 },
      notifyListChanged: { listChangedNotifications += 1 },
      muteDefaults: muteDefaults
    )
    let controller = MLSConversationListController(dependencies: deps)
    await controller.loadConversations()
    #expect(controller.mlsState.conversations.first?.isMuted == false)

    // Mute
    await controller.toggleMute(controller.mlsState.conversations[0])
    #expect(MLSConversationMuteStore.isMuted(accountDID: accountA, conversationID: convoID1, in: muteDefaults))
    #expect(unreadUpdates == 1)
    #expect(listChangedNotifications == 1)
    #expect(controller.mlsState.conversations.first?.isMuted == true)

    // Unmute
    await controller.toggleMute(controller.mlsState.conversations[0])
    #expect(!MLSConversationMuteStore.isMuted(accountDID: accountA, conversationID: convoID1, in: muteDefaults))
    #expect(unreadUpdates == 2)
    #expect(listChangedNotifications == 2)
    #expect(controller.mlsState.conversations.first?.isMuted == false)
  }

  // MARK: - Delete for Me & Leave Actions

  @Test("deleteForMe hides conversation, removes it from state, posts MLSConversationDeleted, and updates unread badge")
  func deleteForMeRemovesAndNotifies() async {
    let muteDefaults = freshDefaults(prefix: "MLSDeleteForMe")
    let center = NotificationCenter()
    let recorder = NotificationRecorder()
    let token = center.addObserver(
      forName: Notification.Name("MLSConversationDeleted"),
      object: nil,
      queue: nil
    ) { note in
      if let id = note.object as? String {
        recorder.record(id: id, userDID: note.userInfo?["userDID"] as? String)
      }
    }
    defer { center.removeObserver(token) }

    var unreadUpdates = 0
    let convo = makeConversation(id: convoID1, groupID: groupID1, unreadCount: 2)
    let deps = makeDependencies(
      userDID: { accountA },
      fetchConversations: { _, _ in .init(conversations: [convo]) },
      updateMLSUnreadCount: { unreadUpdates += 1 },
      muteDefaults: muteDefaults,
      notificationCenter: center
    )
    let controller = MLSConversationListController(dependencies: deps)
    await controller.loadConversations()

    let didDelete = controller.deleteForMe(convo, targetDID: accountA)

    #expect(didDelete)
    #expect(controller.mlsState.conversations.isEmpty)
    #expect(unreadUpdates == 1)
    #expect(recorder.all.count == 1)
    #expect(recorder.all.first?.id == convoID1)
    #expect(recorder.all.first?.userDID == accountA)
    #expect(MLSDeletedForMe(accountDID: accountA, defaults: muteDefaults).isHidden(convoID1, latestMessageAt: nil))
  }

  @Test("leave removes conversation, purges image cache, posts MLSConversationLeft, and updates unread badge")
  func leaveRemovesAndNotifies() async {
    let center = NotificationCenter()
    let recorder = NotificationRecorder()
    let token = center.addObserver(
      forName: Notification.Name("MLSConversationLeft"),
      object: nil,
      queue: nil
    ) { note in
      if let id = note.object as? String {
        recorder.record(id: id)
      }
    }
    defer { center.removeObserver(token) }

    var unreadUpdates = 0
    var purgedAccounts: [String] = []
    let convo = makeConversation(id: convoID1, groupID: groupID1)
    let deps = makeDependencies(
      userDID: { accountA },
      fetchConversations: { _, _ in .init(conversations: [convo]) },
      updateMLSUnreadCount: { unreadUpdates += 1 },
      leaveConversation: { _ in self.accountA },
      purgeImageCache: { purgedAccounts.append($0) },
      notificationCenter: center
    )
    let controller = MLSConversationListController(dependencies: deps)
    await controller.loadConversations()

    let didLeave = await controller.leave(convo)

    #expect(didLeave)
    #expect(controller.mlsState.conversations.isEmpty)
    #expect(purgedAccounts == [accountA])
    #expect(recorder.ids == [convoID1])
    #expect(unreadUpdates == 1)
  }

  @Test("leave keeps conversation visible when coordinator leave throws")
  func leaveFailureKeepsConversationVisible() async {
    let convo = makeConversation(id: convoID1, groupID: groupID1)
    let deps = makeDependencies(
      userDID: { accountA },
      fetchConversations: { _, _ in .init(conversations: [convo]) },
      leaveConversation: { _ in throw StubError.leaveFailed }
    )
    let controller = MLSConversationListController(dependencies: deps)
    await controller.loadConversations()

    let didLeave = await controller.leave(convo)

    #expect(!didLeave)
    #expect(controller.mlsState.conversations.map(\.conversationID) == [convoID1])
  }

  // MARK: - Initialization & Spaces Notice Dismissal

  @Test("handleAppear triggers initializeMLS when needed")
  func handleAppearInitializesMLSWhenNeeded() async {
    var initCalls = 0
    let deps = makeDependencies(
      userDID: { accountA },
      needsInit: { true },
      initializeMLS: { initCalls += 1 },
      fetchConversations: { _, _ in .init(conversations: []) }
    )
    let controller = MLSConversationListController(dependencies: deps)

    controller.handleAppear()
    await Task.yield()
    try? await Task.sleep(for: .milliseconds(20))
    controller.handleDisappear()

    #expect(initCalls == 1)
  }

  @Test("Spaces notice dismissal persists per account and reason")
  func spacesNoticeDismissalPersists() {
    let spacesDefaults = freshDefaults(prefix: "MLSSpacesDismiss")
    let deps = makeDependencies(
      userDID: { accountA },
      fetchConversations: { _, _ in .init(conversations: []) },
      spacesDefaults: spacesDefaults
    )
    let controller = MLSConversationListController(dependencies: deps)
    let eligibility = SpacesEligibilityStatus(
      eligible: false,
      reason: .missingOAuthScopes,
      blueskyDmsAvailable: true,
      userMessage: "Missing OAuth scopes"
    )

    #expect(!controller.isSpacesNoticeDismissed(for: eligibility))
    controller.dismissSpacesNotice(for: eligibility)
    #expect(controller.isSpacesNoticeDismissed(for: eligibility))
    #expect(!controller.isSpacesNoticeDismissed(for: eligibility, accountDID: accountB))
  }

  // MARK: - UnifiedChatCoordinator Integration

  @Test("Feeds mlsState into UnifiedChatCoordinator through single onStateChange sink")
  func feedsUnifiedChatCoordinator() async {
    let convo = makeConversation(id: convoID1, groupID: groupID1)
    let deps = makeDependencies(
      userDID: { accountA },
      fetchConversations: { _, _ in .init(conversations: [convo]) }
    )
    let controller = MLSConversationListController(dependencies: deps)
    let coordinator = UnifiedChatCoordinator()
    coordinator.mlsEnabled = true
    controller.onStateChange = { newState in
      coordinator.mlsState = newState
    }

    await controller.loadConversations()

    #expect(coordinator.conversations.map(\.id) == [convoID1])
  }
}
