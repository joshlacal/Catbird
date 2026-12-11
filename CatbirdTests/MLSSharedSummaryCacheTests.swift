import CatbirdMLSCore
import Foundation
import Testing
@testable import Catbird

@Suite("MLS Shared Summary Cache & Batched Reads Tests")
struct MLSSharedSummaryCacheTests {
  private final class BatchConcurrencyProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var currentActive = 0
    private var maxActive = 0
    private var callCount = 0

    func enter() {
      lock.lock()
      currentActive += 1
      callCount += 1
      if currentActive > maxActive {
        maxActive = currentActive
      }
      lock.unlock()
    }

    func exit() {
      lock.lock()
      currentActive -= 1
      lock.unlock()
    }

    func snapshot() -> (maxActive: Int, callCount: Int) {
      lock.lock()
      defer { lock.unlock() }
      return (maxActive, callCount)
    }
  }

  private func makeMessageRow(
    id: String,
    conversationID: String,
    groupID: Data,
    epoch: Int64,
    seq: Int64,
    senderDID: String,
    text: String,
    createdAtMs: Int64
  ) throws -> MLSMessageRow {
    let payloadJSON = try String(
      data: MLSMessagePayload.text(text).encodeToJSON(),
      encoding: .utf8
    ) ?? "{}"
    return MLSMessageRow(
      messageId: id,
      conversationId: conversationID,
      groupId: groupID,
      epoch: epoch,
      seq: seq,
      senderDid: senderDID,
      senderDeviceId: "dev-1",
      plaintextJson: payloadJSON,
      createdAtMs: createdAtMs,
      isOwn: false
    )
  }

  private func makeConversationRow(
    id: String,
    groupByte: UInt8,
    epoch: Int64 = 2,
    generation: Int64 = 1,
    lastSeq: Int64 = 1,
    title: String? = nil,
    updatedAtMs: Int64
  ) -> MLSConversationRow {
    MLSConversationRow(
      conversationId: id,
      groupId: Data([groupByte]),
      generation: generation,
      epoch: epoch,
      lastSeq: lastSeq,
      sequencerDid: "did:web:chat.catbird.blue#atproto_mls",
      spaceUri: nil,
      title: title,
      unreadCount: 0,
      updatedAtMs: updatedAtMs
    )
  }

  @Test("Hydrating 100 uncached conversations runs bounded concurrent batches and matches serial sorting")
  @MainActor
  func hydrate100ConversationsConcurrentlyMatchesSerialOrder() async throws {
    let userDID = "did:plc:batchself000000000001"
    let peerPrefix = "did:plc:batchpeer0000000"

    var convos: [MLSConversationModel] = []
    var updatedAtMsByID: [String: Int64] = [:]
    var lastSeqByID: [String: Int64] = [:]
    var messagesByConvo: [String: [MLSMessageRow]] = [:]
    var membersByConvo: [String: [String]] = [:]

    for idx in 0..<100 {
      let id = String(format: "00000000-0000-4000-8000-%012d", idx)
      let peerDID = String(format: "%@%05d", peerPrefix, idx)
      // Deliberately non-monotonic timestamps to verify deterministic sort order.
      let updatedMs = Int64(1_730_000_000_000 + ((idx * 37) % 100) * 1_000)
      updatedAtMsByID[id] = updatedMs
      lastSeqByID[id] = 1
      let ts = Date(timeIntervalSince1970: Double(updatedMs) / 1_000.0)
      let groupID = Data([UInt8(idx & 0xff)])
      convos.append(
        MLSConversationModel(
          conversationID: id,
          currentUserDID: userDID,
          groupID: groupID,
          epoch: 2,
          generation: 1,
          createdAt: ts,
          updatedAt: ts,
          lastMessageAt: ts,
          unreadCount: idx % 3
        )
      )
      messagesByConvo[id] = [
        try makeMessageRow(
          id: "msg-\(idx)",
          conversationID: id,
          groupID: groupID,
          epoch: 2,
          seq: 1,
          senderDID: peerDID,
          text: "Message \(idx)",
          createdAtMs: updatedMs
        )
      ]
      membersByConvo[id] = [userDID, peerDID]
    }

    let immutableMessages = messagesByConvo
    let immutableMembers = membersByConvo

    let serialCache = MLSConversationSummaryCache(accountDID: userDID)
    let serialHydrated = await serialCache.hydrate(
      acceptedConversations: convos,
      rawUpdatedAtMsByConvoID: updatedAtMsByID,
      rawLastSeqByConvoID: lastSeqByID,
      userDID: userDID,
      deletedForMe: nil,
      listMessages: { convoID, _, _ in immutableMessages[convoID] ?? [] },
      listMembers: { convoID in immutableMembers[convoID] ?? [] }
    )

    let sharedMemberCache = MLSConversationMemberCache(accountDID: userDID)
    let batchedCache = MLSConversationSummaryCache(accountDID: userDID, memberCache: sharedMemberCache)
    let messagesProbe = BatchConcurrencyProbe()
    let membersProbe = BatchConcurrencyProbe()
    let cap = 5

    let batchedHydrated = await batchedCache.hydrate(
      acceptedConversations: convos,
      rawUpdatedAtMsByConvoID: updatedAtMsByID,
      rawLastSeqByConvoID: lastSeqByID,
      userDID: userDID,
      deletedForMe: nil,
      maxConcurrentReads: cap,
      listMessagesBatch: { ids, _, _, maxConcurrent in
        await MLSClientCoordinator.runBoundedBatch(keys: ids, maxConcurrent: maxConcurrent) { id in
          messagesProbe.enter()
          try? await Task.sleep(nanoseconds: 2_000_000)
          messagesProbe.exit()
          return immutableMessages[id] ?? []
        }
      },
      listMessagesPage: { convoID, _, _ in immutableMessages[convoID] ?? [] },
      listMembersBatch: { ids, maxConcurrent in
        await MLSClientCoordinator.runBoundedBatch(keys: ids, maxConcurrent: maxConcurrent) { id in
          membersProbe.enter()
          try? await Task.sleep(nanoseconds: 2_000_000)
          membersProbe.exit()
          return immutableMembers[id] ?? []
        }
      }
    )

    #expect(batchedHydrated.conversations.map(\.conversationID) == serialHydrated.conversations.map(\.conversationID))
    #expect(batchedHydrated.lastMessages == serialHydrated.lastMessages)
    #expect(batchedHydrated.unreadCounts == serialHydrated.unreadCounts)
    #expect(batchedHydrated.latestActivity == serialHydrated.latestActivity)

    let msgStats = messagesProbe.snapshot()
    let memStats = membersProbe.snapshot()
    #expect(msgStats.callCount == 100)
    #expect(memStats.callCount == 100)
    #expect(msgStats.maxActive > 1)
    #expect(msgStats.maxActive <= cap)
    #expect(memStats.maxActive > 1)
    #expect(memStats.maxActive <= cap)

    // Peer-DID lookup index is now warm in sharedMemberCache.
    let targetPeer = String(format: "%@%05d", peerPrefix, 42)
    let expectedConvoID = String(format: "00000000-0000-4000-8000-%012d", 42)
    #expect(sharedMemberCache.conversationIDs(forPeerDID: targetPeer) == [expectedConvoID])
  }

  @Test("MLSConversationSummaryCache invalidates on PlatformChangeEvent and isolates accounts on switch")
  @MainActor
  func summaryCacheEventInvalidationAndAccountIsolation() async throws {
    let accountA = "did:plc:accounta000000000001"
    let accountB = "did:plc:accountb000000000002"
    let peerDID = "did:plc:eventpeer00000000003"

    let sharedMemberCache = MLSConversationMemberCache(accountDID: accountA)
    let cache = MLSConversationSummaryCache(accountDID: accountA, memberCache: sharedMemberCache)

    let convoID = "00000000-0000-4000-8000-000000000001"
    let groupID = Data([0x0A])
    let ts = Date(timeIntervalSince1970: 1_730_000_000)
    let convo = MLSConversationModel(
      conversationID: convoID,
      currentUserDID: accountA,
      groupID: groupID,
      epoch: 1,
      generation: 0,
      createdAt: ts,
      updatedAt: ts,
      lastMessageAt: ts,
      unreadCount: 0
    )
    let row = try makeMessageRow(
      id: "m-1",
      conversationID: convoID,
      groupID: groupID,
      epoch: 1,
      seq: 1,
      senderDID: peerDID,
      text: "Hello",
      createdAtMs: 1_730_000_000_000
    )

    var messageCalls = 0
    var memberCalls = 0
    _ = await cache.hydrate(
      acceptedConversations: [convo],
      rawUpdatedAtMsByConvoID: [convoID: 1_730_000_000_000],
      rawLastSeqByConvoID: [convoID: 1],
      userDID: accountA,
      deletedForMe: nil,
      listMessages: { _, _, _ in
        messageCalls += 1
        return [row]
      },
      listMembers: { _ in
        memberCalls += 1
        return [accountA, peerDID]
      }
    )
    #expect(messageCalls == 1)
    #expect(memberCalls == 1)

    // .messagesUpdated invalidates summary only; member cache stays warm.
    cache.handlePlatformChange(.messagesUpdated(conversationId: convoID))
    messageCalls = 0
    memberCalls = 0
    _ = await cache.hydrate(
      acceptedConversations: [convo],
      rawUpdatedAtMsByConvoID: [convoID: 1_730_000_000_000],
      rawLastSeqByConvoID: [convoID: 1],
      userDID: accountA,
      deletedForMe: nil,
      listMessages: { _, _, _ in
        messageCalls += 1
        return [row]
      },
      listMembers: { _ in
        memberCalls += 1
        return [accountA, peerDID]
      }
    )
    #expect(messageCalls == 1)
    #expect(memberCalls == 0)

    // .groupMetadataUpdated invalidates both summary and member cache.
    cache.handlePlatformChange(.groupMetadataUpdated(conversationId: convoID))
    messageCalls = 0
    memberCalls = 0
    _ = await cache.hydrate(
      acceptedConversations: [convo],
      rawUpdatedAtMsByConvoID: [convoID: 1_730_000_000_000],
      rawLastSeqByConvoID: [convoID: 1],
      userDID: accountA,
      deletedForMe: nil,
      listMessages: { _, _, _ in
        messageCalls += 1
        return [row]
      },
      listMembers: { _ in
        memberCalls += 1
        return [accountA, peerDID]
      }
    )
    #expect(messageCalls == 1)
    #expect(memberCalls == 1)

    // Switching to account B clears account A entries completely.
    cache.resetIfNeeded(for: accountB)
    #expect(sharedMemberCache.conversationIDs(forPeerDID: peerDID).isEmpty)
  }

  @Test("ExistingConversationFinder resolves warm direct chats with zero FFI calls and batches cold misses")
  @MainActor
  func existingConversationFinderWarmAndColdLookups() async {
    let selfDID = "did:plc:finderself0000000001"
    let peerDID = "did:plc:finderpeer0000000002"
    let otherDID = "did:plc:finderother000000003"
    let memberCache = MLSConversationMemberCache(accountDID: selfDID)

    let rows = [
      makeConversationRow(id: "convo-other", groupByte: 1, updatedAtMs: 5_000),
      makeConversationRow(id: "convo-direct-old", groupByte: 2, updatedAtMs: 2_000),
      makeConversationRow(id: "convo-direct-new", groupByte: 3, updatedAtMs: 4_000),
    ]

    var batchInvocations: [[String]] = []
    let coldMatch = await ExistingConversationFinder.resolveEncryptedDirect(
      with: peerDID,
      selfDID: selfDID,
      rows: rows,
      memberCache: memberCache
    ) { uncachedIDs in
      batchInvocations.append(uncachedIDs)
      return [
        "convo-other": [selfDID, otherDID],
        "convo-direct-old": [selfDID, peerDID],
        "convo-direct-new": [selfDID, peerDID],
      ]
    }

    #expect(coldMatch?.id == "convo-direct-new")
    #expect(batchInvocations.count == 1)
    #expect(Set(batchInvocations[0]) == Set(["convo-other", "convo-direct-old", "convo-direct-new"]))

    // Second lookup on warm cache makes zero listMembers batch calls.
    batchInvocations.removeAll()
    let warmMatch = await ExistingConversationFinder.resolveEncryptedDirect(
      with: peerDID,
      selfDID: selfDID,
      rows: rows,
      memberCache: memberCache
    ) { uncachedIDs in
      batchInvocations.append(uncachedIDs)
      return [:]
    }

    #expect(warmMatch?.id == "convo-direct-new")
    #expect(batchInvocations.isEmpty)
  }

  @Test("MLSDirectChatStart reuses shared member cache and batches only uncached rows after sync")
  @MainActor
  func directChatStartLookupReusesCacheAcrossSync() async {
    let selfDID = "did:plc:startself00000000001"
    let peerDID = "did:plc:startpeer00000000002"
    let otherDID = "did:plc:startother0000000003"
    let memberCache = MLSConversationMemberCache(accountDID: selfDID)

    let initialRows = [
      makeConversationRow(id: "convo-1", groupByte: 1, updatedAtMs: 1_000),
      makeConversationRow(id: "convo-2", groupByte: 2, updatedAtMs: 2_000),
    ]

    var fetchedBatches: [[String]] = []
    let beforeSync = await MLSDirectChatStart.lookupExistingDirectConversationID(
      recipientDID: peerDID,
      currentUserDID: selfDID,
      requests: [],
      rows: initialRows,
      memberCache: memberCache
    ) { uncachedIDs in
      fetchedBatches.append(uncachedIDs)
      return [
        "convo-1": [selfDID, otherDID],
        "convo-2": [selfDID, otherDID, peerDID],
      ]
    }
    #expect(beforeSync == nil)
    #expect(fetchedBatches == [["convo-1", "convo-2"]])

    // After sync, a new 1:1 conversation arrives; only the new uncached row is fetched.
    fetchedBatches.removeAll()
    let postSyncRows = initialRows + [
      makeConversationRow(id: "convo-direct-synced", groupByte: 3, updatedAtMs: 3_000)
    ]
    let afterSync = await MLSDirectChatStart.lookupExistingDirectConversationID(
      recipientDID: peerDID,
      currentUserDID: selfDID,
      requests: [],
      rows: postSyncRows,
      memberCache: memberCache
    ) { uncachedIDs in
      fetchedBatches.append(uncachedIDs)
      return ["convo-direct-synced": [selfDID, peerDID]]
    }
    #expect(afterSync == "convo-direct-synced")
    #expect(fetchedBatches == [["convo-direct-synced"]])
  }

  @Test("MLSBlockCoordinator reuses valid cached recent senders and batches uncached scans")
  @MainActor
  func blockCoordinatorReusesCachedSendersAndBatchesUncached() async throws {
    let selfDID = "did:plc:blockself00000000001"
    let blockedDID = "did:plc:blockedpeer000000002"
    let safeDID = "did:plc:safepeer000000000003"
    let memberCache = MLSConversationMemberCache(accountDID: selfDID)

    let rowCachedHit = makeConversationRow(id: "convo-cached-hit", groupByte: 1, updatedAtMs: 3_000)
    let rowCachedClean = makeConversationRow(id: "convo-cached-clean", groupByte: 2, updatedAtMs: 2_000)
    let rowNeedsScan = makeConversationRow(id: "convo-needs-scan", groupByte: 3, updatedAtMs: 1_000)

    // Pre-populate cache: hit from a 20-message hydration, and complete clean from a 20-message hydration.
    memberCache.setRecentSenders(
      [blockedDID],
      for: rowCachedHit.conversationId,
      version: .init(row: rowCachedHit),
      coveredLimit: 20,
      isComplete: false
    )
    memberCache.setRecentSenders(
      [safeDID],
      for: rowCachedClean.conversationId,
      version: .init(row: rowCachedClean),
      coveredLimit: 20,
      isComplete: true
    )

    var requestedIDs: [[String]] = []
    let blockedMessage = try makeMessageRow(
      id: "m-block",
      conversationID: rowNeedsScan.conversationId,
      groupID: rowNeedsScan.groupId,
      epoch: rowNeedsScan.epoch,
      seq: 1,
      senderDID: blockedDID,
      text: "hi",
      createdAtMs: 1_000
    )

    let affected = await MLSBlockCoordinator.resolveAffectedConversations(
      for: blockedDID,
      selfDID: selfDID,
      rows: [rowCachedHit, rowCachedClean, rowNeedsScan],
      memberCache: memberCache
    ) { ids, _ in
      requestedIDs.append(ids)
      return [rowNeedsScan.conversationId: [blockedMessage]]
    }

    #expect(affected.map(\.conversationID) == ["convo-cached-hit", "convo-needs-scan"])
    #expect(requestedIDs == [["convo-needs-scan"]])

    // Re-running now hits cache for all three rows with zero FFI calls.
    requestedIDs.removeAll()
    let affectedAgain = await MLSBlockCoordinator.resolveAffectedConversations(
      for: blockedDID,
      selfDID: selfDID,
      rows: [rowCachedHit, rowCachedClean, rowNeedsScan],
      memberCache: memberCache
    ) { ids, _ in
      requestedIDs.append(ids)
      return [:]
    }
    #expect(affectedAgain.map(\.conversationID) == ["convo-cached-hit", "convo-needs-scan"])
    #expect(requestedIDs.isEmpty)
  }
}
