import CatbirdMLSCore
import Foundation
import Testing
@testable import Catbird

@MainActor
@Suite("MLSConversationListController")
struct MLSConversationListControllerTests {

  private enum TestError: Error {
    case leaveFailed
  }

  private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Value

    init(_ value: Value) {
      self.storage = value
    }

    var value: Value {
      lock.lock()
      defer { lock.unlock() }
      return storage
    }

    func mutate(_ transform: (inout Value) -> Void) {
      lock.lock()
      defer { lock.unlock() }
      transform(&storage)
    }
  }

  private let aliceDID = "did:plc:alice00000000000000001"
  private let bobDID = "did:plc:bob0000000000000000002"
  private let canonicalID1 = "550e8400-e29b-41d4-a716-446655440000"
  private let canonicalID2 = "6ba7b810-9dad-41d1-80b4-00c04fd430c8"
  private let canonicalID3 = "7c9e6679-7425-40de-944b-e07fc1f90ae7"
  private let groupHex1 = "00112233445566778899aabbccddeeff"
  private let groupHex2 = "112233445566778899aabbccddeeff00"
  private let groupHex3 = "2233445566778899aabbccddeeff0011"
  private let groupData1 = Data([0x00, 0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff])
  private let groupData2 = Data([0x11, 0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff, 0x00])
  private let groupData3 = Data([0x22, 0x33, 0x44, 0x55, 0x66, 0x77, 0x88, 0x99, 0xaa, 0xbb, 0xcc, 0xdd, 0xee, 0xff, 0x00, 0x11])

  @MainActor
  private final class Harness {
    var currentUserDID: String
    var isMLSRuntimeAllowed = true
    var spacesEligibility: SpacesEligibilityStatus?
    var hasMLSCoordinator = true
    var recordedEnrollments: Set<String> = []
    var initializeMLSCalls = 0
    var reloadIfStaleCalls = 0
    var unreadCountUpdates = 0
    var purgedImageCacheDIDs: [String] = []
    var listMessagesCalls = 0
    var listMembersCalls = 0
    var leftConversationIDs: [String] = []
    var rawItems: [MLSConversationListController.RawConversationItem] = []
    var onListConversations: (@MainActor () async throws -> [MLSConversationListController.RawConversationItem])?
    var onListMessages: (@MainActor (String, Int64?, UInt32) async throws -> [MLSMessageRow])?
    var onLeaveConversation: (@MainActor (String) async throws -> Void)?
    let mlsDefaults: UserDefaults
    let spacesNoticeDefaults: UserDefaults
    let notificationCenter = NotificationCenter()

    init(userDID: String) {
      self.currentUserDID = userDID
      let suiteA = "MLSConversationListControllerTests.mls.\(UUID().uuidString)"
      let suiteB = "MLSConversationListControllerTests.spaces.\(UUID().uuidString)"
      self.mlsDefaults = UserDefaults(suiteName: suiteA)!
      self.spacesNoticeDefaults = UserDefaults(suiteName: suiteB)!
    }

    func makeController() -> MLSConversationListController {
      let deps = MLSConversationListController.Dependencies(
        currentUserDID: { self.currentUserDID },
        isMLSRuntimeAllowed: { self.isMLSRuntimeAllowed },
        spacesEligibility: { self.spacesEligibility },
        hasMLSCoordinator: { self.hasMLSCoordinator },
        hasRecordedMLSEnrollment: { self.recordedEnrollments.contains($0) },
        initializeMLS: { self.initializeMLSCalls += 1 },
        reloadMLSConversationsIfStale: { _ in self.reloadIfStaleCalls += 1 },
        updateMLSUnreadCount: { self.unreadCountUpdates += 1 },
        openCoordinator: { userDID in
          MLSConversationListController.CoordinatorHandle(
            accountDid: userDID,
            lastChangeEvent: nil,
            listConversations: { _ in
              if let custom = self.onListConversations {
                return try await custom()
              }
              return self.rawItems
            },
            listMessages: { convoID, beforeSeq, limit in
              self.listMessagesCalls += 1
              if let custom = self.onListMessages {
                return try await custom(convoID, beforeSeq, limit)
              }
              return []
            },
            listMembers: { _ in
              self.listMembersCalls += 1
              return [userDID]
            },
            markConversationRead: { _, _ in },
            acknowledgeEntriesUpTo: { _, _ in },
            advanceReadState: { _, _ in },
            leaveConversation: { convoID in
              if let custom = self.onLeaveConversation {
                try await custom(convoID)
              } else {
                self.leftConversationIDs.append(convoID)
              }
            }
          )
        },
        withMLSConversationListChanges: { observe in
          let (stream, continuation) = AsyncStream<Void>.makeStream()
          continuation.finish()
          await observe(stream)
        },
        getCachedProfiles: { dids in
          Dictionary(
            uniqueKeysWithValues: dids.map { did in
              (
                MLSProfileEnricher.canonicalDID(did),
                MLSProfileEnricher.ProfileData(
                  did: did,
                  handle: "user.bsky.social",
                  displayName: "User",
                  avatarURL: nil
                )
              )
            }
          )
        },
        didsNeedingRefresh: { _ in [] },
        ensureProfiles: { _, _ in [:] },
        purgeImageCache: { did in
          self.purgedImageCacheDIDs.append(did)
        },
        mlsDefaults: mlsDefaults,
        spacesNoticeDefaults: spacesNoticeDefaults,
        notificationCenter: notificationCenter,
        fallbackPollInterval: .seconds(120)
      )
      return MLSConversationListController(dependencies: deps)
    }
  }

  private func makeConversation(
    id: String,
    groupID: Data,
    userDID: String,
    requestState: MLSRequestState = .none,
    unreadCount: Int = 0,
    updatedAt: Date = Date(timeIntervalSince1970: 1_730_000_000)
  ) -> MLSConversationModel {
    MLSConversationModel(
      conversationID: id,
      currentUserDID: userDID,
      groupID: groupID,
      epoch: 1,
      generation: 1,
      sequencerDID: "did:web:mls.catbird.blue",
      title: "Chat \(id.prefix(6))",
      createdAt: updatedAt,
      updatedAt: updatedAt,
      lastMessageAt: updatedAt,
      unreadCount: unreadCount,
      requestState: requestState
    )
  }

  @Test("Pending inbound requests are excluded from main list while canonical IDs are retained")
  func filtersPendingInboundRequestsWhilePreservingCanonicalIDs() async {
    let harness = Harness(userDID: aliceDID)
    let accepted = makeConversation(id: canonicalID1, groupID: groupData1, userDID: aliceDID, requestState: .none)
    let pendingInbound = makeConversation(id: canonicalID2, groupID: groupData2, userDID: aliceDID, requestState: .pendingInbound)
    let pendingOutbound = makeConversation(id: canonicalID3, groupID: groupData3, userDID: aliceDID, requestState: .pendingOutbound)
    harness.rawItems = [
      .init(model: accepted),
      .init(model: pendingInbound),
      .init(model: pendingOutbound),
    ]

    let controller = harness.makeController()
    await controller.loadConversations()

    let visibleIDs = Set(controller.mlsState.conversations.map(\.conversationID))
    #expect(visibleIDs == Set([canonicalID1, canonicalID3]))
    #expect(!visibleIDs.contains(canonicalID2))
    #expect(controller.lastCanonicalIDs == Set([canonicalID1, canonicalID2, canonicalID3]))
    #expect(controller.hasLoadedMLSList)
  }

  @Test("Non-canonical and raw-only rows are excluded while healthy canonical rows survive")
  func excludesNonCanonicalRowsWhileHealthyRowsSurvive() async {
    let harness = Harness(userDID: aliceDID)
    let healthy = makeConversation(id: canonicalID1, groupID: groupData1, userDID: aliceDID)
    let rawOnly = makeConversation(id: groupHex2, groupID: groupData2, userDID: aliceDID)
    let uppercaseMalformed = makeConversation(id: canonicalID3.uppercased(), groupID: groupData3, userDID: aliceDID)
    harness.rawItems = [
      .init(model: healthy),
      .init(model: rawOnly),
      .init(model: uppercaseMalformed),
    ]

    let controller = harness.makeController()
    await controller.loadConversations()

    #expect(controller.mlsState.conversations.map(\.conversationID) == [canonicalID1])
    #expect(controller.lastCanonicalIDs == Set([canonicalID1]))
  }

  @Test("Ambiguous identity rows fail closed without hydrating")
  func ambiguousIdentityRowsFailClosed() async {
    let harness = Harness(userDID: aliceDID)
    let first = makeConversation(id: canonicalID1, groupID: groupData1, userDID: aliceDID)
    let conflicting = makeConversation(id: canonicalID2, groupID: groupData1, userDID: aliceDID)
    harness.rawItems = [.init(model: first), .init(model: conflicting)]

    let controller = harness.makeController()
    await controller.loadConversations()

    #expect(controller.mlsState.conversations.isEmpty)
    #expect(harness.listMessagesCalls == 0)
    #expect(harness.listMembersCalls == 0)
  }

  @Test("Account switch before hydration drops stale load without hydrating")
  func accountSwitchBeforeHydrationDropsStaleLoad() async {
    let harness = Harness(userDID: aliceDID)
    let aliceConvo = makeConversation(id: canonicalID1, groupID: groupData1, userDID: aliceDID)
    harness.onListConversations = {
      harness.currentUserDID = self.bobDID
      return [.init(model: aliceConvo)]
    }

    let controller = harness.makeController()
    await controller.loadConversations()

    #expect(harness.listMessagesCalls == 0)
    #expect(harness.listMembersCalls == 0)
    #expect(controller.mlsState.conversations.isEmpty)
  }

  @Test("Account switch during hydration discards stale results")
  func accountSwitchDuringHydrationDiscardsStaleResults() async {
    let harness = Harness(userDID: aliceDID)
    let aliceConvo = makeConversation(id: canonicalID1, groupID: groupData1, userDID: aliceDID)
    harness.rawItems = [.init(model: aliceConvo)]

    let controller = harness.makeController()
    harness.onListMessages = { _, _, _ in
      harness.currentUserDID = self.bobDID
      controller.resetForAccountSwitch()
      return []
    }

    await controller.loadConversations()

    #expect(controller.mlsState.conversations.isEmpty)
    #expect(controller.lastCanonicalIDs.isEmpty)
  }

  @Test("toggleMute persists via MLSConversationMuteStore and updates unread count")
  func toggleMutePersistsViaMuteStoreAndUpdatesUnreadBadge() async throws {
    let harness = Harness(userDID: aliceDID)
    let convo = makeConversation(id: canonicalID1, groupID: groupData1, userDID: aliceDID, unreadCount: 3)
    harness.rawItems = [.init(model: convo)]

    let controller = harness.makeController()
    await controller.loadConversations()
    #expect(controller.mlsState.conversations.first?.isMuted == false)

    let loadedUnmuted = try #require(controller.mlsState.conversations.first)
    await controller.toggleMute(loadedUnmuted)

    #expect(MLSConversationMuteStore.isMuted(accountDID: aliceDID, conversationID: canonicalID1, in: harness.mlsDefaults))
    #expect(harness.unreadCountUpdates == 1)
    #expect(controller.mlsState.conversations.first?.isMuted == true)

    let loadedMuted = try #require(controller.mlsState.conversations.first)
    await controller.toggleMute(loadedMuted)

    #expect(!MLSConversationMuteStore.isMuted(accountDID: aliceDID, conversationID: canonicalID1, in: harness.mlsDefaults))
    #expect(harness.unreadCountUpdates == 2)
    #expect(controller.mlsState.conversations.first?.isMuted == false)
  }

  @Test("leave removes conversation, posts MLSConversationLeft, and guards account switch and errors")
  func leaveBehaviorAndGuards() async {
    let harness = Harness(userDID: aliceDID)
    let convo1 = makeConversation(id: canonicalID1, groupID: groupData1, userDID: aliceDID)
    let convo2 = makeConversation(id: canonicalID2, groupID: groupData2, userDID: aliceDID)
    harness.rawItems = [.init(model: convo1), .init(model: convo2)]

    let controller = harness.makeController()
    await controller.loadConversations()

    let postedLeftIDs = LockedBox<[String]>([])
    let token = harness.notificationCenter.addObserver(
      forName: Notification.Name("MLSConversationLeft"),
      object: nil,
      queue: nil
    ) { note in
      if let id = note.object as? String {
        postedLeftIDs.mutate { $0.append(id) }
      }
    }
    defer { harness.notificationCenter.removeObserver(token) }

    // 1. Failure keeps conversation visible locally
    harness.onLeaveConversation = { _ in throw TestError.leaveFailed }
    await controller.leave(convo1)
    #expect(controller.mlsState.conversations.count == 2)
    #expect(postedLeftIDs.value.isEmpty)
    #expect(harness.unreadCountUpdates == 0)

    // 2. Success removes conversation, purges image cache, posts notification, updates unread count
    harness.onLeaveConversation = nil
    await controller.leave(convo1)
    #expect(controller.mlsState.conversations.map(\.conversationID) == [canonicalID2])
    #expect(!controller.lastCanonicalIDs.contains(canonicalID1))
    #expect(postedLeftIDs.value == [canonicalID1])
    #expect(harness.unreadCountUpdates == 1)
    #expect(harness.purgedImageCacheDIDs == [aliceDID])

    // 3. Account switch during leave drops UI mutation, notification, and unread count update
    harness.onLeaveConversation = { _ in
      harness.currentUserDID = self.bobDID
    }
    await controller.leave(convo2)
    #expect(postedLeftIDs.value == [canonicalID1])
    #expect(harness.unreadCountUpdates == 1)
  }

  @Test("deleteForMe hides locally, posts MLSConversationDeleted, and drops on account mismatch")
  func deleteForMeBehaviorAndAccountGuard() async {
    let harness = Harness(userDID: aliceDID)
    let convo = makeConversation(id: canonicalID1, groupID: groupData1, userDID: aliceDID)
    harness.rawItems = [.init(model: convo)]

    let controller = harness.makeController()
    await controller.loadConversations()

    let deletedNotes = LockedBox<[(id: String, did: String?)]>([])
    let token = harness.notificationCenter.addObserver(
      forName: Notification.Name("MLSConversationDeleted"),
      object: nil,
      queue: nil
    ) { note in
      if let id = note.object as? String {
        let userDID = note.userInfo?["userDID"] as? String
        deletedNotes.mutate { $0.append((id, userDID)) }
      }
    }
    defer { harness.notificationCenter.removeObserver(token) }

    // Mismatched targetDID drops mutation
    controller.deleteForMe(convo, targetDID: bobDID)
    #expect(controller.mlsState.conversations.count == 1)
    #expect(deletedNotes.value.isEmpty)
    #expect(harness.unreadCountUpdates == 0)

    // Matching targetDID hides locally and posts notification
    controller.deleteForMe(convo, targetDID: aliceDID)
    #expect(controller.mlsState.conversations.isEmpty)
    #expect(deletedNotes.value.count == 1)
    #expect(deletedNotes.value.first?.id == canonicalID1)
    #expect(deletedNotes.value.first?.did == aliceDID)
    #expect(harness.unreadCountUpdates == 1)

    // Subsequent reload keeps it hidden
    await controller.loadConversations()
    #expect(controller.mlsState.conversations.isEmpty)
  }

  @Test("onAppear triggers initializeMLS when needed and skips when already initialized")
  func onAppearInitializeMLSBehavior() async {
    let harness = Harness(userDID: aliceDID)
    harness.spacesEligibility = nil
    harness.hasMLSCoordinator = false

    let controller = harness.makeController()
    controller.onAppear()
    await Task.yield()
    await Task.yield()
    controller.onDisappear()
    #expect(harness.initializeMLSCalls == 1)

    // Already eligible, coordinator present, and enrollment recorded -> skip initializeMLS
    harness.spacesEligibility = SpacesEligibilityStatus(
      eligible: true,
      reason: .available,
      blueskyDmsAvailable: true,
      userMessage: ""
    )
    harness.hasMLSCoordinator = true
    harness.recordedEnrollments.insert(aliceDID)

    controller.onAppear()
    await Task.yield()
    await Task.yield()
    controller.onDisappear()
    #expect(harness.initializeMLSCalls == 1)
  }

  @Test("Spaces notice dismissal is scoped per account and reason")
  func spacesNoticeDismissalScoping() {
    let harness = Harness(userDID: aliceDID)
    let controller = harness.makeController()

    let missingScopes = SpacesEligibilityStatus(
      eligible: false,
      reason: .missingOAuthScopes,
      blueskyDmsAvailable: true,
      userMessage: "Re-authorize"
    )
    let unsupportedPDS = SpacesEligibilityStatus(
      eligible: false,
      reason: .pdsDoesNotSupportSpaces,
      blueskyDmsAvailable: true,
      userMessage: "Unsupported"
    )

    #expect(!controller.isSpacesNoticeDismissed(for: missingScopes))
    controller.dismissSpacesNotice(for: missingScopes)
    #expect(controller.isSpacesNoticeDismissed(for: missingScopes))
    #expect(!controller.isSpacesNoticeDismissed(for: unsupportedPDS))

    harness.currentUserDID = bobDID
    #expect(!controller.isSpacesNoticeDismissed(for: missingScopes))
  }

  @Test("canonicalMLSRoute resolves raw group alias and rejects raw-only rows")
  func canonicalMLSRouteResolution() async {
    let harness = Harness(userDID: aliceDID)
    let canonical = makeConversation(id: canonicalID1, groupID: groupData1, userDID: aliceDID)
    let alias = makeConversation(id: groupHex1, groupID: groupData1, userDID: aliceDID)
    let rawOnly = makeConversation(id: groupHex2, groupID: groupData2, userDID: aliceDID)
    harness.rawItems = [.init(model: canonical), .init(model: alias), .init(model: rawOnly)]

    let controller = harness.makeController()
    #expect(await controller.canonicalMLSRoute(for: canonicalID1) == canonicalID1)
    #expect(await controller.canonicalMLSRoute(for: groupHex1) == canonicalID1)
    #expect(await controller.canonicalMLSRoute(for: groupHex2) == nil)
  }
}
