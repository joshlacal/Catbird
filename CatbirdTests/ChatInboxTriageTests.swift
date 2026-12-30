import CatbirdMLSCore
import Foundation
import Petrel
import Testing
@testable import Catbird

@Suite("Chat inbox triage store")
struct ChatInboxTriageStoreTests {
  private func makeIsolatedDefaults() throws -> (UserDefaults, String) {
    let suite = "ChatInboxTriageStoreTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    return (defaults, suite)
  }

  @Test("Pins persist in order per account, match DID case-insensitively, and cap at 9")
  func pinOrderLimitAndAccountIsolation() throws {
    let (defaults, suite) = try makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    let accountA = "did:plc:AccountA111111111111"
    let accountALower = "did:plc:accounta111111111111"
    let accountB = "did:plc:accountb222222222222"

    for index in 1...9 {
      let result = ChatInboxTriageStore.pin(
        accountDID: accountA,
        conversationID: "convo-\(index)",
        in: defaults
      )
      #expect(result == .pinned)
    }

    #expect(ChatInboxTriageStore.pinnedIDs(accountDID: accountALower, in: defaults).count == 9)
    #expect(ChatInboxTriageStore.pinnedIDs(accountDID: accountALower, in: defaults).first == "convo-1")
    #expect(ChatInboxTriageStore.pinnedIDs(accountDID: accountALower, in: defaults).last == "convo-9")

    // Pinning a 10th conversation returns limitReached without dropping existing pins.
    let tenth = ChatInboxTriageStore.pin(
      accountDID: accountA,
      conversationID: "convo-10",
      in: defaults
    )
    #expect(tenth == .limitReached(max: 9))
    #expect(!ChatInboxTriageStore.isPinned(accountDID: accountA, conversationID: "convo-10", in: defaults))
    #expect(ChatInboxTriageStore.pinnedIDs(accountDID: accountA, in: defaults).count == 9)

    // Account B is completely isolated from Account A's pins.
    #expect(ChatInboxTriageStore.pinnedIDs(accountDID: accountB, in: defaults).isEmpty)
    #expect(ChatInboxTriageStore.pin(accountDID: accountB, conversationID: "convo-10", in: defaults) == .pinned)

    // Unpinning one frees a slot for Account A.
    #expect(
      ChatInboxTriageStore.togglePin(
        accountDID: accountALower,
        conversationID: "convo-3",
        in: defaults
      ) == .unpinned
    )
    #expect(ChatInboxTriageStore.togglePin(accountDID: accountA, conversationID: "convo-10", in: defaults) == .pinned)
    #expect(ChatInboxTriageStore.pinnedIDs(accountDID: accountA, in: defaults).count == 9)
    #expect(ChatInboxTriageStore.isPinned(accountDID: accountA, conversationID: "convo-10", in: defaults))
  }

  @Test("Manual unread flags persist per account and clear individually or all at once")
  func manualUnreadLifecycle() throws {
    let (defaults, suite) = try makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    let accountA = "did:plc:accounta111111111111"
    let accountB = "did:plc:accountb222222222222"

    ChatInboxTriageStore.setManuallyUnread(true, accountDID: accountA, conversationID: "c1", in: defaults)
    ChatInboxTriageStore.setManuallyUnread(true, accountDID: accountA, conversationID: "c2", in: defaults)
    ChatInboxTriageStore.setManuallyUnread(true, accountDID: accountB, conversationID: "c3", in: defaults)

    #expect(ChatInboxTriageStore.isManuallyUnread(accountDID: accountA, conversationID: "c1", in: defaults))
    #expect(ChatInboxTriageStore.isManuallyUnread(accountDID: accountA, conversationID: "c2", in: defaults))
    #expect(!ChatInboxTriageStore.isManuallyUnread(accountDID: accountB, conversationID: "c1", in: defaults))

    ChatInboxTriageStore.clearManualUnread(accountDID: accountA, conversationID: "c1", in: defaults)
    #expect(!ChatInboxTriageStore.isManuallyUnread(accountDID: accountA, conversationID: "c1", in: defaults))
    #expect(ChatInboxTriageStore.isManuallyUnread(accountDID: accountA, conversationID: "c2", in: defaults))

    ChatInboxTriageStore.clearAllManualUnread(accountDID: accountA, in: defaults)
    #expect(ChatInboxTriageStore.manualUnreadIDs(accountDID: accountA, in: defaults).isEmpty)
    #expect(ChatInboxTriageStore.isManuallyUnread(accountDID: accountB, conversationID: "c3", in: defaults))
  }

  @Test("removeConversation clears both pin and manual unread state")
  func removeConversationClearsPinAndManualUnread() throws {
    let (defaults, suite) = try makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    let account = "did:plc:accounta111111111111"
    ChatInboxTriageStore.pin(accountDID: account, conversationID: "c1", in: defaults)
    ChatInboxTriageStore.setManuallyUnread(true, accountDID: account, conversationID: "c1", in: defaults)

    ChatInboxTriageStore.removeConversation(accountDID: account, conversationID: "c1", in: defaults)

    #expect(!ChatInboxTriageStore.isPinned(accountDID: account, conversationID: "c1", in: defaults))
    #expect(!ChatInboxTriageStore.isManuallyUnread(accountDID: account, conversationID: "c1", in: defaults))
  }

  @Test("removeAll clears both keys for the removed account while preserving other accounts")
  func removeAllClearsOnlyRemovedAccount() throws {
    let (defaults, suite) = try makeIsolatedDefaults()
    defer { defaults.removePersistentDomain(forName: suite) }

    let accountA = "did:plc:AccountA111111111111"
    let accountB = "did:plc:accountb222222222222"

    ChatInboxTriageStore.pin(accountDID: accountA, conversationID: "a-pin-1", in: defaults)
    ChatInboxTriageStore.setManuallyUnread(true, accountDID: accountA, conversationID: "a-unread-1", in: defaults)
    ChatInboxTriageStore.pin(accountDID: accountB, conversationID: "b-pin-1", in: defaults)
    ChatInboxTriageStore.pin(accountDID: accountB, conversationID: "b-pin-2", in: defaults)
    ChatInboxTriageStore.setManuallyUnread(true, accountDID: accountB, conversationID: "b-unread-1", in: defaults)

    ChatInboxTriageStore.removeAll(accountDID: accountA.lowercased(), in: defaults)

    #expect(ChatInboxTriageStore.pinnedIDs(accountDID: accountA, in: defaults).isEmpty)
    #expect(ChatInboxTriageStore.manualUnreadIDs(accountDID: accountA, in: defaults).isEmpty)
    #expect(defaults.object(forKey: ChatInboxTriageStore.pinnedKey(accountDID: accountA)) == nil)
    #expect(defaults.object(forKey: ChatInboxTriageStore.manualUnreadKey(accountDID: accountA)) == nil)

    #expect(ChatInboxTriageStore.pinnedIDs(accountDID: accountB, in: defaults) == ["b-pin-1", "b-pin-2"])
    #expect(ChatInboxTriageStore.manualUnreadIDs(accountDID: accountB, in: defaults) == ["b-unread-1"])
  }

  @Test("Badge effectiveUnread adds 1 for manually-unread read threads without double-counting")
  func badgeEffectiveUnreadCalculation() {
    #expect(ChatUnreadBadge.effectiveUnread(serverUnread: 0, isManuallyUnread: false) == 0)
    #expect(ChatUnreadBadge.effectiveUnread(serverUnread: 0, isManuallyUnread: true) == 1)
    #expect(ChatUnreadBadge.effectiveUnread(serverUnread: 4, isManuallyUnread: true) == 4)
    #expect(ChatUnreadBadge.effectiveUnread(serverUnread: 2, isManuallyUnread: false) == 2)

    let total = ChatUnreadBadge.total([
      (unread: ChatUnreadBadge.effectiveUnread(serverUnread: 0, isManuallyUnread: true), isMuted: false),
      (unread: ChatUnreadBadge.effectiveUnread(serverUnread: 0, isManuallyUnread: true), isMuted: true),
      (unread: ChatUnreadBadge.effectiveUnread(serverUnread: 3, isManuallyUnread: false), isMuted: false)
    ])
    #expect(total == 4)
  }
}

@Suite("Chat inbox coordinator partitioning & filters")
@MainActor
struct ChatInboxCoordinatorTriageTests {
  private func makeProfile(did: String, handle: String, name: String) throws -> ChatBskyActorDefs.ProfileViewBasic {
    try ChatBskyActorDefs.ProfileViewBasic(
      did: DID(didString: did),
      handle: Handle(handleString: handle),
      displayName: name,
      avatar: nil,
      associated: nil,
      viewer: nil,
      labels: nil,
      createdAt: nil,
      chatDisabled: nil,
      verification: nil,
      kind: nil
    )
  }

  private func makeBlueskyConvo(
    id: String,
    meDID: String = "did:plc:me11111111111111111",
    unreadCount: Int = 0,
    muted: Bool = false
  ) throws -> ChatBskyConvoDefs.ConvoView {
    let currentUser = try makeProfile(did: meDID, handle: "me.test", name: "Me")
    let peer = try makeProfile(did: "did:plc:peer\(id)", handle: "\(id).test", name: "Peer \(id)")
    return ChatBskyConvoDefs.ConvoView(
      id: id,
      rev: "rev-\(id)",
      members: [currentUser, peer],
      lastMessage: nil,
      lastReaction: nil,
      muted: muted,
      status: .accepted,
      unreadCount: unreadCount,
      kind: nil
    )
  }

  private func makeMLSConvo(
    id: String,
    meDID: String = "did:plc:me11111111111111111",
    title: String,
    updatedAt: Date
  ) -> MLSConversationModel {
    MLSConversationModel(
      conversationID: id,
      currentUserDID: meDID,
      groupID: Data([0x01, 0x02]),
      title: title,
      lastMessageAt: updatedAt
    )
  }

  @Test("Coordinator partitions pinned and unpinned conversations while preserving order in each")
  func coordinatorPartitionsPreservingOrder() throws {
    let coordinator = UnifiedChatCoordinator()
    coordinator.mlsEnabled = true

    let now = Date()
    let firstBluesky = try makeBlueskyConvo(id: "bsky-1", unreadCount: 0)
    let secondBluesky = try makeBlueskyConvo(id: "bsky-2", unreadCount: 2)
    let thirdBluesky = try makeBlueskyConvo(id: "bsky-3", unreadCount: 0)
    coordinator.blueskyConversations = [firstBluesky, secondBluesky, thirdBluesky]

    let firstMLS = makeMLSConvo(id: "mls-1", title: "Design Crew", updatedAt: now)
    let secondMLS = makeMLSConvo(id: "mls-2", title: "Security Ops", updatedAt: now.addingTimeInterval(-600))
    var mlsState = MLSConversationListState()
    mlsState.conversations = [firstMLS, secondMLS]
    mlsState.unreadCounts = ["mls-1": 0, "mls-2": 1]
    mlsState.latestActivity = ["mls-1": now, "mls-2": now.addingTimeInterval(-600)]
    coordinator.mlsState = mlsState

    coordinator.pinnedConversationIDs = ["bsky-3", "mls-1"]
    coordinator.manuallyUnreadConversationIDs = ["bsky-1", "mls-1"]

    // Pinned partition keeps merged activity/server order (mls-1 before bsky-3).
    #expect(coordinator.pinnedConversations.map(\.id) == ["mls-1", "bsky-3"])
    #expect(coordinator.unpinnedConversations.map(\.id) == ["mls-2", "bsky-1", "bsky-2"])

    // Unread filter keeps matching pinned threads at the top and includes manual-unread rows.
    let unread = coordinator.filteredPartitions(for: .unread)
    #expect(unread.pinned.map(\.id) == ["mls-1"])
    #expect(unread.unpinned.map(\.id) == ["mls-2", "bsky-1", "bsky-2"])

    // Encrypted filter returns only MLS chats, keeping pinned MLS on top.
    let encrypted = coordinator.filteredPartitions(for: .encrypted)
    #expect(encrypted.pinned.map(\.id) == ["mls-1"])
    #expect(encrypted.unpinned.map(\.id) == ["mls-2"])

    // Bluesky filter returns only Bluesky DMs, keeping pinned Bluesky on top.
    let bluesky = coordinator.filteredPartitions(for: .bluesky)
    #expect(bluesky.pinned.map(\.id) == ["bsky-3"])
    #expect(bluesky.unpinned.map(\.id) == ["bsky-1", "bsky-2"])
  }

  @Test("Protocol filter chips hide when MLS is disabled and active filter falls back to All")
  func protocolChipsHideWhenMLSDisabled() {
    #expect(ChatInboxFilter.availableFilters(mlsEnabled: true) == [.all, .unread, .encrypted, .bluesky])
    #expect(ChatInboxFilter.availableFilters(mlsEnabled: false) == [.all, .unread])

    let session = ChatTabSessionController()
    session.coordinator.mlsEnabled = true
    session.activeFilter = .encrypted
    #expect(session.effectiveFilter == .encrypted)

    session.coordinator.mlsEnabled = false
    #expect(session.availableFilters == [.all, .unread])
    #expect(session.effectiveFilter == .all)
  }

  @Test("Account switch resets filter to All and loads only the active account's pins and manual unread flags")
  func accountSwitchResetsFilterAndIsolatesTriageState() async throws {
    let suite = "ChatInboxSessionTriageTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let clientA = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let clientB = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    let accountA = AppState(userDID: "did:plc:accounta111111111111", client: clientA)
    let accountB = AppState(userDID: "did:plc:accountb222222222222", client: clientB)

    ChatInboxTriageStore.pin(accountDID: accountB.userDID, conversationID: "convo-b1", in: defaults)
    ChatInboxTriageStore.setManuallyUnread(true, accountDID: accountB.userDID, conversationID: "convo-b2", in: defaults)

    let session = ChatTabSessionController(triageDefaults: defaults)
    let convoA = try makeBlueskyConvo(id: "convo-a1", meDID: accountA.userDID)
    session.syncAcceptedConversations([convoA], appState: accountA)
    session.coordinator.mlsEnabled = true
    session.activeFilter = .unread
    #expect(session.togglePin(conversationID: "convo-a1", appState: accountA) == .pinned)
    session.setManualUnread(true, conversationID: "convo-a1", appState: accountA)

    #expect(session.coordinator.isPinned("convo-a1"))
    #expect(session.coordinator.isManuallyUnread("convo-a1"))

    // Switch to Account B: filter resets to All, Account A's pins/unread do not leak, Account B's load.
    let didReset = session.resetUnifiedListForCurrentAccountIfNeeded(appState: accountB)
    #expect(didReset)
    #expect(session.activeFilter == .all)
    #expect(!session.coordinator.isPinned("convo-a1"))
    #expect(!session.coordinator.isManuallyUnread("convo-a1"))
    #expect(session.coordinator.isPinned("convo-b1"))
    #expect(session.coordinator.isManuallyUnread("convo-b2"))

    // Switch back to Account A: routine account switch preserves Account A's pins and unread markers.
    let didSwitchBack = session.resetUnifiedListForCurrentAccountIfNeeded(appState: accountA)
    #expect(didSwitchBack)
    #expect(session.coordinator.isPinned("convo-a1"))
    #expect(session.coordinator.isManuallyUnread("convo-a1"))
    #expect(!session.coordinator.isPinned("convo-b1"))
    #expect(!session.coordinator.isManuallyUnread("convo-b2"))
  }

  @Test("AppStateManager.removeAccount clears triage keys for the removed account while preserving the other account")
  func accountRemovalClearsRemovedAccountTriageWhilePreservingOtherAccount() async throws {
    let suite = "ChatInboxAccountRemovalTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let accountA = "did:plc:removea\(UUID().uuidString.prefix(8).lowercased())"
    let accountB = "did:plc:keepb\(UUID().uuidString.prefix(8).lowercased())"

    ChatInboxTriageStore.pin(accountDID: accountA, conversationID: "a-pin-1", in: defaults)
    ChatInboxTriageStore.setManuallyUnread(true, accountDID: accountA, conversationID: "a-unread-1", in: defaults)
    ChatInboxTriageStore.pin(accountDID: accountB, conversationID: "b-pin-1", in: defaults)
    ChatInboxTriageStore.setManuallyUnread(true, accountDID: accountB, conversationID: "b-unread-1", in: defaults)

    let manager = AppStateManager.isolatedForTesting()
    manager.setChatInboxTriageDefaultsForTesting(defaults)

    // Removes Account A through the secondary-account path (not cached in authenticatedStates).
    try await manager.removeAccount(accountA)

    #expect(defaults.object(forKey: ChatInboxTriageStore.pinnedKey(accountDID: accountA)) == nil)
    #expect(defaults.object(forKey: ChatInboxTriageStore.manualUnreadKey(accountDID: accountA)) == nil)

    let reloadedA = ChatTabSessionController(triageDefaults: defaults)
    reloadedA.reloadTriageState(for: accountA)
    #expect(reloadedA.coordinator.pinnedConversationIDs.isEmpty)
    #expect(reloadedA.coordinator.manuallyUnreadConversationIDs.isEmpty)

    let reloadedB = ChatTabSessionController(triageDefaults: defaults)
    reloadedB.reloadTriageState(for: accountB)
    #expect(reloadedB.coordinator.pinnedConversationIDs == ["b-pin-1"])
    #expect(reloadedB.coordinator.manuallyUnreadConversationIDs == ["b-unread-1"])
  }
}
