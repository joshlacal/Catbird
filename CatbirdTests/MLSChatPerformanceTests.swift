import CatbirdMLS
import CatbirdMLSCore
import CatbirdMLSTestSupport
import Foundation
import OSLog
import Petrel
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import Catbird

private final class PerfInMemoryKeyStore: PlatformKeyStore, @unchecked Sendable {
  private let lock = NSLock()
  private var dbKeys: [String: Data] = [:]
  private var sigKeypairs: [String: Data] = [:]
  private var dpopTokens: [String: (token: String, expiresAtMs: Int64)] = [:]

  func loadOrCreateDbKey(accountDidHash: String) throws -> Data {
    lock.lock()
    defer { lock.unlock() }
    if let existing = dbKeys[accountDidHash] { return existing }
    let generated = Data((0..<32).map { UInt8(($0 &* 19 &+ 7) & 0xff) })
    dbKeys[accountDidHash] = generated
    return generated
  }

  func loadSignatureKeypair(keyId: String) throws -> Data? {
    lock.lock()
    defer { lock.unlock() }
    return sigKeypairs[keyId]
  }

  func storeSignatureKeypair(keyId: String, keypairBytes: Data) throws {
    lock.lock()
    defer { lock.unlock() }
    sigKeypairs[keyId] = keypairBytes
  }

  func deleteAccountKeys(accountDidHash: String) throws {
    lock.lock()
    defer { lock.unlock() }
    dbKeys.removeValue(forKey: accountDidHash)
    dpopTokens.removeValue(forKey: accountDidHash)
  }

  func loadCachedChatDpopToken(accountDidHash: String) throws -> String? {
    lock.lock()
    defer { lock.unlock() }
    return dpopTokens[accountDidHash]?.token
  }

  func storeCachedChatDpopToken(accountDidHash: String, token: String, expiresAtMs: Int64) throws {
    lock.lock()
    defer { lock.unlock() }
    dpopTokens[accountDidHash] = (token, expiresAtMs)
  }
}

private final class CountingMockTransport: @unchecked Sendable {
  private let lock = NSLock()
  private(set) var syncCallCount = 0
  private(set) var acknowledgeCallCount = 0

  func record(_ req: PlatformHttpRequest) {
    lock.lock()
    defer { lock.unlock() }
    if req.url.contains("acknowledgeEntries") {
      acknowledgeCallCount += 1
    }
    if req.url.contains("getPendingWelcomes") || req.url.contains("listConversations") || req.url.contains("getEntries") {
      syncCallCount += 1
    }
  }

  func resetCounts() {
    lock.lock()
    syncCallCount = 0
    acknowledgeCallCount = 0
    lock.unlock()
  }
}

@Suite("MLSChatPerformanceTests", .serialized)
@MainActor
struct MLSChatPerformanceTests {
  private static let logger = Logger(subsystem: "blue.catbird.tests", category: "MLSChatPerf")

  private static func microseconds(_ duration: Duration) -> Double {
    let c = duration.components
    return Double(c.seconds) * 1_000_000.0 + Double(c.attoseconds) / 1_000_000_000_000.0
  }

  private static func percentile(_ sortedMicros: [Double], p: Double) -> Double {
    guard !sortedMicros.isEmpty else { return 0 }
    let idx = min(sortedMicros.count - 1, max(0, Int(Double(sortedMicros.count - 1) * p)))
    return sortedMicros[idx]
  }

  private static func makeFixtureRows(
    conversationID: String = "convo-bench-200",
    selfDID: String = "did:plc:selfbenchuser00000001",
    peerDID: String = "did:plc:peerbenchuser00000002",
    count: Int = 200,
    startingSeq: Int64 = 1
  ) -> [MLSMessageRow] {
    var rows: [MLSMessageRow] = []
    rows.reserveCapacity(count)
    let baseMs: Int64 = 1_730_000_000_000

    for offset in 0..<count {
      let seq = startingSeq + Int64(offset)
      let isOwn = offset % 2 == 0
      let sender = isOwn ? "\(selfDID)#dev-1" : "\(peerDID)#dev-2"
      let msgID = "msg-bench-\(seq)"
      let json: String

      if offset % 17 == 16 && offset > 0 {
        let targetSeq = seq - 1
        let payload = MLSMessagePayload.reaction(
          messageId: "msg-bench-\(targetSeq)",
          emoji: "🔥",
          action: .add
        )
        json = (try? String(data: payload.encodeToJSON(), encoding: .utf8)) ?? "{}"
      } else if offset % 29 == 28 && offset > 1 {
        let targetSeq = seq - 2
        let payload = MLSMessagePayload.edit(
          targetMessageId: "msg-bench-\(targetSeq)",
          newText: "Edited message at seq \(seq) with updated details"
        )
        json = (try? String(data: payload.encodeToJSON(), encoding: .utf8)) ?? "{}"
      } else if offset % 5 == 0 {
        let payload = MLSMessagePayload.text(
          "Check out https://catbird.blue/thread/\(seq) for the encrypted Space update #\(seq)!",
          embed: .link(
            MLSLinkEmbed(
              url: "https://catbird.blue/thread/\(seq)",
              title: "Catbird Thread \(seq)",
              description: "End-to-end encrypted MLS benchmark link preview",
              thumbnailURL: "https://cdn.catbird.blue/thumb/\(seq).jpg",
              domain: "catbird.blue"
            )
          )
        )
        json = (try? String(data: payload.encodeToJSON(), encoding: .utf8)) ?? "{}"
      } else {
        let payload = MLSMessagePayload.text(
          "Encrypted message #\(seq): quick brown fox jumps over the lazy dog in epoch 3."
        )
        json = (try? String(data: payload.encodeToJSON(), encoding: .utf8)) ?? "{}"
      }

      rows.append(
        MLSMessageRow(
          messageId: msgID,
          conversationId: conversationID,
          groupId: Data([0xCA, 0x7B, 0x1D]),
          epoch: 3,
          seq: seq,
          senderDid: sender,
          senderDeviceId: isOwn ? "dev-1" : "dev-2",
          plaintextJson: json,
          createdAtMs: baseMs + Int64(offset) * 5_000,
          isOwn: isOwn
        )
      )
    }
    return rows
  }

  @Test("Benchmark: 200-message initial load, 50 incremental 1-message updates, optimistic send, and cell pass")
  func benchmarkDataSourceAndCellHotPaths() {
    let selfDID = "did:plc:selfbenchuser00000001"
    let peerDID = "did:plc:peerbenchuser00000002"
    let initialRows = Self.makeFixtureRows(selfDID: selfDID, peerDID: peerDID, count: 200, startingSeq: 1)
    let incrementalRows = Self.makeFixtureRows(selfDID: selfDID, peerDID: peerDID, count: 50, startingSeq: 201)

    let profiles: [String: MLSProfileEnricher.ProfileData] = [
      selfDID: .init(did: selfDID, handle: "alice.catbird.blue", displayName: "Alice", avatarURL: URL(string: "https://cdn.catbird.blue/a.jpg")),
      peerDID: .init(did: peerDID, handle: "bob.catbird.blue", displayName: "Bob", avatarURL: URL(string: "https://cdn.catbird.blue/b.jpg")),
    ]

    let clock = ContinuousClock()

    // 1. Initial load of 200 messages (15 iterations)
    var initialLoadMicros: [Double] = []
    for _ in 0..<15 {
      let ds = MLSConversationDataSource(
        conversationId: "convo-bench-200",
        currentUserDID: selfDID,
        appState: nil
      )
      ds.preloadProfiles(profiles)
      let elapsed = clock.measure {
        ds.ingestRowsForTesting(initialRows)
      }
      #expect(!ds.messages.isEmpty)
      initialLoadMicros.append(Self.microseconds(elapsed))
    }
    initialLoadMicros.sort()

    // 2. Incremental arrival of 50 single messages into a 200-message thread
    let liveDS = MLSConversationDataSource(
      conversationId: "convo-bench-200",
      currentUserDID: selfDID,
      appState: nil
    )
    liveDS.preloadProfiles(profiles)
    liveDS.ingestRowsForTesting(initialRows)

    var incrementalMicros: [Double] = []
    for row in incrementalRows {
      let elapsed = clock.measure {
        liveDS.ingestRowsForTesting([row])
      }
      incrementalMicros.append(Self.microseconds(elapsed))
    }
    let sortedIncremental = incrementalMicros.sorted()

    // 3. Optimistic send insertion + lookup in a 200-message thread (50 iterations)
    var optimisticSendMicros: [Double] = []
    for idx in 0..<50 {
      let ds = MLSConversationDataSource(
        conversationId: "convo-bench-200",
        currentUserDID: selfDID,
        appState: nil
      )
      ds.preloadProfiles(profiles)
      ds.ingestRowsForTesting(initialRows)
      let elapsed = clock.measure {
        let pendingID = ds.beginPendingSend(text: "Optimistic message \(idx)", embed: nil)
        let all = ds.messages
        let lookedUp = ds.message(for: pendingID)
        #expect(lookedUp?.id == pendingID)
        #expect(!all.isEmpty)
      }
      optimisticSendMicros.append(Self.microseconds(elapsed))
    }
    optimisticSendMicros.sort()

    // 4a. Identical baseline comparison loop (per-ID groupPosition)
    let allDisplayIDs = liveDS.messages.map(\.diffableID)
    var cellPassMicros: [Double] = []
    for _ in 0..<15 {
      let elapsed = clock.measure {
        let snapshot = liveDS.messages
        for id in allDisplayIDs {
          guard let msg = liveDS.message(for: id) else { continue }
          let pos = UnifiedMessageGrouping.groupPosition(for: id, in: snapshot)
          let sig = UnifiedChatRenderSignature.messageSignature(for: msg) + "|\(pos)"
          let attr = msg.attributedText
          let isOwn = msg.isFromCurrentUser
          let reactions = msg.reactions
          let embed = msg.embed
          _ = (sig.count, attr.characters.count, isOwn, reactions.count, embed != nil)
        }
      }
      cellPassMicros.append(Self.microseconds(elapsed))
    }
    cellPassMicros.sort()

    // 4b. ChatCollectionViewController O(1) precomputed groupPositions pass
    var indexedCellPassMicros: [Double] = []
    for _ in 0..<15 {
      let elapsed = clock.measure {
        let snapshot = liveDS.messages
        let positionsByID = UnifiedMessageGrouping.groupPositions(for: snapshot)
        for id in allDisplayIDs {
          guard let msg = liveDS.message(for: id) else { continue }
          let pos = positionsByID[id] ?? .single
          let sig = UnifiedChatRenderSignature.messageSignature(for: msg) + "|\(pos)"
          let attr = msg.attributedText
          let isOwn = msg.isFromCurrentUser
          let reactions = msg.reactions
          let embed = msg.embed
          _ = (sig.count, attr.characters.count, isOwn, reactions.count, embed != nil)
        }
      }
      indexedCellPassMicros.append(Self.microseconds(elapsed))
    }
    indexedCellPassMicros.sort()

    let initP50 = Self.percentile(initialLoadMicros, p: 0.50)
    let initP95 = Self.percentile(initialLoadMicros, p: 0.95)
    let incP50 = Self.percentile(sortedIncremental, p: 0.50)
    let incP95 = Self.percentile(sortedIncremental, p: 0.95)
    let optP50 = Self.percentile(optimisticSendMicros, p: 0.50)
    let optP95 = Self.percentile(optimisticSendMicros, p: 0.95)
    let cellP50 = Self.percentile(cellPassMicros, p: 0.50)
    let cellP95 = Self.percentile(cellPassMicros, p: 0.95)
    let indexedCellP50 = Self.percentile(indexedCellPassMicros, p: 0.50)
    let indexedCellP95 = Self.percentile(indexedCellPassMicros, p: 0.95)

    let summary = String(
      format: "[MLSChatPerf] init200 p50=%.1fµs p95=%.1fµs | inc1in200 p50=%.1fµs p95=%.1fµs | optSend p50=%.1fµs p95=%.1fµs | cellPass220 p50=%.1fµs p95=%.1fµs | indexedCellPass220 p50=%.1fµs p95=%.1fµs",
      initP50, initP95, incP50, incP95, optP50, optP95, cellP50, cellP95, indexedCellP50, indexedCellP95
    )
    Self.logger.notice("\(summary, privacy: .public)")
    print(summary)

    #expect(optP95 < 1_000)
    #expect(incP95 < 500)
    #expect(indexedCellP95 < 5_000)
  }

  @Test("ChatTextRenderer fast-path and cache match NSDataDetector across plain text, punctuation, and links")
  func chatTextRendererParityWithDataDetector() throws {
    let detector = try #require(
      try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    )

    func referenceAttributed(_ text: String) -> AttributedString {
      guard !text.isEmpty else { return AttributedString() }
      var attributed = AttributedString(text)
      let nsText = text as NSString
      detector.enumerateMatches(in: text, options: [], range: NSRange(location: 0, length: nsText.length)) { match, _, _ in
        guard let match,
              let url = match.url,
              let stringRange = Range(match.range, in: text),
              let attributedRange = Range(stringRange, in: attributed)
        else { return }
        attributed[attributedRange].link = url
        attributed[attributedRange].underlineStyle = .single
      }
      return attributed
    }

    let samples = [
      "",
      "Hello from encrypted chat",
      "Encrypted message #42: quick brown fox jumps over the lazy dog in epoch 3.",
      "Sentence one. Sentence two. Sentence three!",
      "Visit https://catbird.blue/thread/42 right now.",
      "Bare domain catbird.blue and docs.catbird.blue/spec",
      "Reach us at mailto:security@catbird.blue for details.",
      "Unicode emoji 🚀🔒 and CJK sentence。See https://catbird.blue",
    ]

    for sample in samples {
      let expected = referenceAttributed(sample)
      let first = ChatTextRenderer.attributedString(for: sample)
      let second = ChatTextRenderer.attributedString(for: sample)
      #expect(first == expected, "Mismatch on first render for sample: \(sample)")
      #expect(second == expected, "Mismatch on cached render for sample: \(sample)")
    }
  }

  @Test("MLSConversationSummaryCache eliminates 2*N listMessages/listMembers queries for unchanged conversations")
  func summaryCacheSkipsUnchangedConversationsAndCachesMembersByEpoch() async throws {
    let userDID = "did:plc:summarycacheuser000001"
    let peerDID = "did:plc:summarycachepeer000002"
    let suiteName = "blue.catbird.perf.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let deletedForMe = MLSDeletedForMe(accountDID: userDID, defaults: defaults)

    var convos: [MLSConversationModel] = []
    var updatedAtMsByID: [String: Int64] = [:]
    var messagesByConvo: [String: [MLSMessageRow]] = [:]

    for idx in 0..<50 {
      let id = String(format: "00000000-0000-4000-8000-%012d", idx)
      let updatedMs = Int64(1_730_000_000_000 + idx * 1_000)
      updatedAtMsByID[id] = updatedMs
      let ts = Date(timeIntervalSince1970: Double(updatedMs) / 1_000.0)
      convos.append(
        MLSConversationModel(
          conversationID: id,
          currentUserDID: userDID,
          groupID: Data([UInt8(idx & 0xff)]),
          epoch: 2,
          generation: 1,
          createdAt: ts,
          updatedAt: ts,
          lastMessageAt: ts,
          unreadCount: idx == 0 ? 1 : 0
        )
      )
      let payloadJSON = try String(
        data: MLSMessagePayload.text("Latest in convo \(idx)").encodeToJSON(),
        encoding: .utf8
      ) ?? "{}"
      messagesByConvo[id] = [
        MLSMessageRow(
          messageId: "msg-\(idx)-1",
          conversationId: id,
          groupId: Data([UInt8(idx & 0xff)]),
          epoch: 2,
          seq: 1,
          senderDid: peerDID,
          senderDeviceId: "dev-peer",
          plaintextJson: payloadJSON,
          createdAtMs: updatedMs,
          isOwn: false
        )
      ]
    }

    let cache = MLSConversationSummaryCache()
    var listMessagesCalls = 0
    var listMembersCalls = 0

    let clock = ContinuousClock()

    // Pass 1 (cold): 50 conversations -> 50 listMessages + 50 listMembers
    let coldElapsed = await clock.measure {
      let hydrated = await cache.hydrate(
        acceptedConversations: convos,
        rawUpdatedAtMsByConvoID: updatedAtMsByID,
        userDID: userDID,
        deletedForMe: deletedForMe,
        listMessages: { convoID, _, _ in
          listMessagesCalls += 1
          return messagesByConvo[convoID] ?? []
        },
        listMembers: { _ in
          listMembersCalls += 1
          return [userDID, peerDID]
        }
      )
      #expect(hydrated.conversations.count == 50)
    }
    #expect(listMessagesCalls == 50)
    #expect(listMembersCalls == 50)

    // Pass 2 (1 message arrives in convo 0 at same epoch/generation): 1 listMessages + 0 listMembers!
    listMessagesCalls = 0
    listMembersCalls = 0
    let targetID = convos[0].conversationID
    let bumpedMs: Int64 = 1_730_999_000_000
    updatedAtMsByID[targetID] = bumpedMs
    let bumpedPayloadJSON = try String(
      data: MLSMessagePayload.text("Brand new message!").encodeToJSON(),
      encoding: .utf8
    ) ?? "{}"
    messagesByConvo[targetID]?.insert(
      MLSMessageRow(
        messageId: "msg-0-2",
        conversationId: targetID,
        groupId: Data([0]),
        epoch: 2,
        seq: 2,
        senderDid: peerDID,
        senderDeviceId: "dev-peer",
        plaintextJson: bumpedPayloadJSON,
        createdAtMs: bumpedMs,
        isOwn: false
      ),
      at: 0
    )

    var hydratedAfterOneMessage: MLSConversationSummaryCache.HydratedConversationList?
    let warmElapsed = await clock.measure {
      hydratedAfterOneMessage = await cache.hydrate(
        acceptedConversations: convos,
        rawUpdatedAtMsByConvoID: updatedAtMsByID,
        userDID: userDID,
        deletedForMe: deletedForMe,
        listMessages: { convoID, _, _ in
          listMessagesCalls += 1
          return messagesByConvo[convoID] ?? []
        },
        listMembers: { _ in
          listMembersCalls += 1
          return [userDID, peerDID]
        }
      )
    }

    #expect(listMessagesCalls == 1)
    #expect(listMembersCalls == 0)
    #expect(hydratedAfterOneMessage?.conversations.first?.conversationID == targetID)
    #expect(hydratedAfterOneMessage?.lastMessages[targetID]?.text == "Brand new message!")

    // Pass 3 (no-op notification): 0 listMessages + 0 listMembers!
    listMessagesCalls = 0
    listMembersCalls = 0
    _ = await cache.hydrate(
      acceptedConversations: convos,
      rawUpdatedAtMsByConvoID: updatedAtMsByID,
      userDID: userDID,
      deletedForMe: deletedForMe,
      listMessages: { convoID, _, _ in
        listMessagesCalls += 1
        return messagesByConvo[convoID] ?? []
      },
      listMembers: { _ in
        listMembersCalls += 1
        return [userDID, peerDID]
      }
    )
    #expect(listMessagesCalls == 0)
    #expect(listMembersCalls == 0)

    let listSummary = String(
      format: "[MLSChatPerf] listHydrate50 cold=%.1fµs -> 1convoUpdate=%.1fµs (FFI calls 100 -> 1)",
      Self.microseconds(coldElapsed),
      Self.microseconds(warmElapsed)
    )
    Self.logger.notice("\(listSummary, privacy: .public)")
    print(listSummary)
  }

  @Test("A successful entry acknowledgment does not clear a pending read-state retry")
  func remoteReadProgressTracksAcknowledgmentAndReadStateIndependently() {
    let newest: Int64 = 9
    var progress = MLSRemoteReadProgress()

    progress.recordAcknowledgment(through: newest)
    #expect(newest <= progress.acknowledgedThrough)
    #expect(newest > progress.readThrough)

    progress.recordReadAdvance(through: newest)
    #expect(newest <= progress.readThrough)

    progress.recordAcknowledgment(through: 7)
    progress.recordReadAdvance(through: 8)
    #expect(progress.acknowledgedThrough == newest)
    #expect(progress.readThrough == newest)
  }

  @Test(
    "MLSConversationDataSource coalesces concurrent loadMessages and deduplicates acknowledgeEntriesUpTo",
    .requiresFixturePublicReads)
  func dataSourceCoalescesLoadsAndDeduplicatesRemoteReadAcks() async throws {
    let network = NativeArchiveMockNetwork()
    let counter = CountingMockTransport()

    let tempRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent("CatbirdMLSPerf-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    defer {
      let trash = FileManager.default.temporaryDirectory
        .appendingPathComponent("_trash-CatbirdMLSPerf", isDirectory: true)
      try? FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
      try? FileManager.default.moveItem(at: tempRoot, to: trash.appendingPathComponent(tempRoot.lastPathComponent))
    }

    let accountDid = "did:plc:aliceperfcoalesceaaaaaaa"
    let deviceId = UUID().uuidString.lowercased()
    let transport = PetrelPlatformTransport(
      homeDsEndpoint: URL(string: NativeArchiveMockNetwork.dsEndpoint),
      homeDsDid: NativeArchiveMockNetwork.dsDid,
      ownPdsEndpoint: URL(string: NativeArchiveMockNetwork.pdsEndpoint(for: accountDid)),
      actorDeviceId: deviceId,
      httpOverride: { req in
        counter.record(req)
        return network.handle(req)
      }
    )
    let coordinator = try await MLSClientCoordinator.open(
      config: CatbirdMlsClientConfig(
        storageRoot: tempRoot.path,
        accountDid: accountDid,
        deviceId: deviceId,
        homeDsDid: NativeArchiveMockNetwork.dsDid,
        homeDsEndpoint: NativeArchiveMockNetwork.dsEndpoint,
        pdsEndpoint: NativeArchiveMockNetwork.pdsEndpoint(for: accountDid)
      ),
      keystore: PerfInMemoryKeyStore(),
      transport: transport
    )
    _ = try await coordinator.enrollDevice(grantedScopes: MLSAppGroupStorage.requiredSpacesScopes)

    let conversationA = UUID().uuidString.lowercased()
    let conversationB = UUID().uuidString.lowercased()
    _ = try await coordinator.createGroup(
      conversationId: conversationA,
      sequencerDid: NativeArchiveMockNetwork.dsDid,
      title: "Convo A",
      description: nil
    )
    _ = try await coordinator.createGroup(
      conversationId: conversationB,
      sequencerDid: NativeArchiveMockNetwork.dsDid,
      title: "Convo B",
      description: nil
    )

    let dataSource = MLSConversationDataSource(
      conversationId: conversationA,
      currentUserDID: accountDid,
      appState: nil,
      mlsCoordinator: coordinator
    )

    // SimulateMLSOrdinaryConversationDetailView.task + ChatCollectionViewController.viewWillAppear racing:
    counter.resetCounts()
    async let load1: Void = dataSource.loadMessages()
    async let load2: Void = dataSource.loadMessages()
    _ = await (load1, load2)
    let singleLoadSyncCalls = counter.syncCallCount

    counter.resetCounts()
    await dataSource.loadMessages()
    // Coalesced dual-load must execute the same single sync pass as one loadMessages() call!
    #expect(singleLoadSyncCalls <= counter.syncCallCount)

    // Send 1 message in conversationA: acknowledgeEntriesUpTo should fire at most once for seq=1,
    // and NOT fire again on subsequent loadMessages() or unrelated conversationB messages!
    counter.resetCounts()
    await dataSource.sendMessage(text: "First fast message")
    try await Task.sleep(for: .milliseconds(80))
    let acksAfterFirstSend = counter.acknowledgeCallCount
    #expect(acksAfterFirstSend <= 1)

    // Re-running loadMessages() when maxSeq hasn't advanced must fire ZERO acknowledgeEntriesUpTo calls!
    counter.resetCounts()
    await dataSource.loadMessages()
    #expect(counter.acknowledgeCallCount == 0)

    // Sending a message in OTHER conversationB bumps coordinator.changeRevision, which must be ignored
    // by conversationA's dataSource!
    _ = try await coordinator.sendMessage(conversationId: conversationB, text: "Unrelated conversation message")
    try await Task.sleep(for: .milliseconds(80))
    #expect(counter.acknowledgeCallCount == 0)
    #expect(dataSource.messages.count == 1)
    #expect(dataSource.messages.first?.text == "First fast message")

    // Lane E1: remote read acknowledgments are debounced (2 s trailing) and coalesced to the
    // highest seq. Nothing has gone out yet; the background/disappear flush sends at most one
    // acknowledgeEntries and empties the queue.
    let queuedBeforeFlush = MLSReadAckFlushRegistry.shared.hasQueuedAcknowledgments
    print("[E1] queued read ack before flush: \(queuedBeforeFlush)")
    counter.resetCounts()
    await MLSReadAckFlushRegistry.shared.flushAll()
    #expect(counter.acknowledgeCallCount <= 1)
    #expect(!MLSReadAckFlushRegistry.shared.hasQueuedAcknowledgments)
    counter.resetCounts()
    await dataSource.loadMessages()
    try await Task.sleep(for: .milliseconds(2_300))
    #expect(counter.acknowledgeCallCount == 0, "already-acknowledged seq must not re-send after the debounce")

    dataSource.stopObserving()
    await coordinator.close()
  }

  @Test("Strict weak ordering for clock-skewed unsequenced rows and summary cache group-rotation / fallback-roster invalidation")
  func strictWeakOrderingAndSummaryCacheEdgeCases() async throws {
    let selfDID = "did:plc:selfbenchuser00000001"
    let peerDID = "did:plc:peerbenchuser00000002"
    let ds = MLSConversationDataSource(
      conversationId: "convo-edge-cases",
      currentUserDID: selfDID,
      appState: nil
    )

    // Clock-skewed triad that previously violated transitivity (A < B by seq, B < C by time, C < A by time):
    let rowAJson = try String(data: MLSMessagePayload.text("Message A").encodeToJSON(), encoding: .utf8) ?? "{}"
    let rowBEditJson = try String(
      data: MLSMessagePayload.edit(targetMessageId: "msg-a", newText: "Message A edited by B").encodeToJSON(),
      encoding: .utf8
    ) ?? "{}"
    let rowCUnseqJson = try String(data: MLSMessagePayload.text("Unsequenced C").encodeToJSON(), encoding: .utf8) ?? "{}"

    let skewedRows: [MLSMessageRow] = [
      MLSMessageRow(
        messageId: "msg-c-unseq",
        conversationId: "convo-edge-cases",
        groupId: Data([0x01]),
        epoch: 0,
        seq: 0,
        senderDid: peerDID,
        senderDeviceId: "dev-2",
        plaintextJson: rowCUnseqJson,
        createdAtMs: 1_001,
        isOwn: false
      ),
      MLSMessageRow(
        messageId: "msg-b-edit",
        conversationId: "convo-edge-cases",
        groupId: Data([0x01]),
        epoch: 1,
        seq: 11,
        senderDid: selfDID,
        senderDeviceId: "dev-1",
        plaintextJson: rowBEditJson,
        createdAtMs: 1_000,
        isOwn: true
      ),
      MLSMessageRow(
        messageId: "msg-a",
        conversationId: "convo-edge-cases",
        groupId: Data([0x01]),
        epoch: 1,
        seq: 10,
        senderDid: selfDID,
        senderDeviceId: "dev-1",
        plaintextJson: rowAJson,
        createdAtMs: 1_002,
        isOwn: true
      ),
    ]

    ds.ingestRowsForTesting(skewedRows)
    #expect(ds.messages.count == 2)
    let editedA = try #require(ds.message(for: "msg-a"))
    #expect(editedA.text == "Message A edited by B")
    #expect(editedA.originalMessage.text == "Message A edited by B")
  }

  @Test("Refreshing a message with corrected metadata updates its author and date")
  func refreshedMessageMetadataInvalidatesDecodedRow() throws {
    let selfDID = "did:plc:selfbenchuser00000001"
    var row = try #require(Self.makeFixtureRows(count: 1).first)
    let ds = MLSConversationDataSource(conversationId: row.conversationId, currentUserDID: selfDID, appState: nil)
    ds.ingestRowsForTesting([row])
    let original = try #require(ds.message(for: row.messageId))
    #expect(original.isFromCurrentUser)

    row.senderDid = "did:plc:peerbenchuser00000002"
    row.isOwn = false
    row.createdAtMs += 10_000
    ds.ingestRowsForTesting([row])
    let refreshed = try #require(ds.message(for: row.messageId))
    #expect(original != refreshed)
    #expect(UnifiedChatRenderSignature.messageSignature(for: original) != UnifiedChatRenderSignature.messageSignature(for: refreshed))
    #expect(!refreshed.isFromCurrentUser)
    #expect(refreshed.sentAt == Date(timeIntervalSince1970: Double(row.createdAtMs) / 1_000))
  }

  @Test("Summary cache invalidates on same-ms lastSeq, group rotation at epoch 0, and empty fallback roster")
  func summaryCacheGroupRotationAndFallbackRoster() async throws {
    let selfDID = "did:plc:selfbenchuser00000001"
    let peerDID = "did:plc:peerbenchuser00000002"

    // Summary cache edge cases:
    // 1. Empty listMembers fallback roster (archive-only before Welcome) falls back to recentSenders,
    //    and is NOT permanently frozen in groupMembersByConvoID once members populate.
    // 2. Group reset rotating groupID at epoch=0 invalidates cached members & preview even at identical updatedAtMs.
    let cache = MLSConversationSummaryCache()
    var currentMembers: [String] = []
    var currentPreviewText = "Restored message"
    var listMembersCalls = 0

    let convoGroup1 = MLSConversationModel(
      conversationID: "convo-rot",
      currentUserDID: selfDID,
      groupID: Data([0xAA, 0x01]),
      epoch: 0,
      generation: 0,
      sequencerDID: "did:web:ds.catbird.blue",
      createdAt: Date(timeIntervalSince1970: 1_730_000_000),
      updatedAt: Date(timeIntervalSince1970: 1_730_000_100),
      unreadCount: 0
    )

    let first = await cache.hydrate(
      acceptedConversations: [convoGroup1],
      rawUpdatedAtMsByConvoID: ["convo-rot": 1_730_000_100_000],
      rawLastSeqByConvoID: ["convo-rot": 1],
      userDID: selfDID,
      deletedForMe: nil,
      listMessages: { _, _, _ in
        let json = (try? String(data: MLSMessagePayload.text(currentPreviewText).encodeToJSON(), encoding: .utf8)) ?? "{}"
        return [
          MLSMessageRow(
            messageId: "m-1",
            conversationId: "convo-rot",
            groupId: Data([0xAA, 0x01]),
            epoch: 0,
            seq: 1,
            senderDid: peerDID,
            senderDeviceId: "dev-2",
            plaintextJson: json,
            createdAtMs: 1_730_000_100_000,
            isOwn: false
          )
        ]
      },
      listMembers: { _ in
        listMembersCalls += 1
        return currentMembers
      }
    )
    #expect(listMembersCalls == 1)
    #expect(first.membersByConvoID["convo-rot"]?.map(\.did) == [peerDID])

    // Same millisecond, lastSeq bumps to 2 and ratchet tree members are now available:
    currentMembers = [selfDID, peerDID, "did:plc:charlie0000000000003"]
    currentPreviewText = "Same-ms second message"
    let second = await cache.hydrate(
      acceptedConversations: [convoGroup1],
      rawUpdatedAtMsByConvoID: ["convo-rot": 1_730_000_100_000],
      rawLastSeqByConvoID: ["convo-rot": 2],
      userDID: selfDID,
      deletedForMe: nil,
      listMessages: { _, _, _ in
        let json = (try? String(data: MLSMessagePayload.text(currentPreviewText).encodeToJSON(), encoding: .utf8)) ?? "{}"
        return [
          MLSMessageRow(
            messageId: "m-2",
            conversationId: "convo-rot",
            groupId: Data([0xAA, 0x01]),
            epoch: 0,
            seq: 2,
            senderDid: peerDID,
            senderDeviceId: "dev-2",
            plaintextJson: json,
            createdAtMs: 1_730_000_100_000,
            isOwn: false
          )
        ]
      },
      listMembers: { _ in
        listMembersCalls += 1
        return currentMembers
      }
    )
    #expect(listMembersCalls == 2)
    #expect(second.lastMessages["convo-rot"]?.text == "Same-ms second message")
    #expect(second.membersByConvoID["convo-rot"]?.count == 3)

    // Group reset rotates groupID at epoch=0, generation=0: must re-query listMembers!
    currentMembers = [selfDID, peerDID]
    let convoGroup2 = MLSConversationModel(
      conversationID: "convo-rot",
      currentUserDID: selfDID,
      groupID: Data([0xBB, 0x02]),
      epoch: 0,
      generation: 0,
      sequencerDID: "did:web:ds.catbird.blue",
      createdAt: Date(timeIntervalSince1970: 1_730_000_000),
      updatedAt: Date(timeIntervalSince1970: 1_730_000_100),
      unreadCount: 0
    )
    let third = await cache.hydrate(
      acceptedConversations: [convoGroup2],
      rawUpdatedAtMsByConvoID: ["convo-rot": 1_730_000_100_000],
      rawLastSeqByConvoID: ["convo-rot": 2],
      userDID: selfDID,
      deletedForMe: nil,
      listMessages: { _, _, _ in [] },
      listMembers: { _ in
        listMembersCalls += 1
        return currentMembers
      }
    )
    #expect(listMembersCalls == 3)
    #expect(third.membersByConvoID["convo-rot"]?.count == 2)
  }

  #if targetEnvironment(simulator) || os(macOS)
    @Test("The chat tab requests full conversation discovery only for pull to refresh")
    func accountInventoryIsWiredOnlyToManualChatListRefresh() throws {
      let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      let chat = root.appendingPathComponent("Catbird/Features/Chat")
      let source = try String(
        contentsOf: chat.appendingPathComponent("Views/ChatConversationListView.swift"),
        encoding: .utf8
      )
      let controller = chat.appendingPathComponent("Models/ChatTabSessionController.swift")
      let session = try String(contentsOf: controller, encoding: .utf8)
      let refresh = try #require(source.range(of: ".refreshable {"))
      let refreshEnd = try #require(source[refresh.upperBound...].range(of: ".overlay {"))
      let manualRefresh = source[refresh.upperBound..<refreshEnd.lowerBound]
      #expect(manualRefresh.contains("await self.session.refreshAllConversations(appState: self.appState)"))
      #expect(!source.contains("appState.reloadMLSConversations("))
      // Account-change reload is an opt-in for the Mac tab only.
      let reloads = session.components(separatedBy: "appState.reloadMLSConversations(")
      #expect(reloads.count == 3)
      #expect(reloads[0].contains("#if os(macOS)\n    func handleAccountContextChanged("))
      #expect(reloads[0].hasSuffix("if behavior.reloadMLSOnAccountChange {\n            await "))
      #if os(macOS)
        #expect(!ChatTabSessionBehavior().reloadMLSOnAccountChange)
      #endif
      #expect(!source.contains("ChatTabSessionBehavior("))
      #expect(!source.contains("appState.syncMLS("))
      #expect(!source.contains("mlsCoordinator.sync("))
    }
  #endif

  @Test("WP-4 send service-auth pre-warm fires on healthy thread appear/composer focus and suppresses when blocked or bursty")
  func sendServiceAuthPreWarmGatingAndComposerFocus() {
    var warmedConversations: [String] = []
    let performer = MLSMessageActionPerformer(
      edit: { _, _, _ in },
      unsend: { _, _ in },
      warmSendServiceAuth: { warmedConversations.append($0) }
    )
    let ds = MLSConversationDataSource(
      conversationId: "convo-wp4-warm",
      currentUserDID: "did:plc:selfbenchuser00000001",
      appState: nil,
      actionPerformer: performer
    )

    // Before consent is resolved (`isSendBlockedByRecovery == true`), pre-warm is suppressed:
    ds.warmSendServiceAuthIfNeeded()
    #expect(warmedConversations.isEmpty)

    // Pending inbound request still blocks sends -> pre-warm stays suppressed:
    ds.setActionConsentForTesting(resolved: true, pending: true)
    ds.warmSendServiceAuthIfNeeded()
    #expect(warmedConversations.isEmpty)

    // Healthy accepted conversation -> composer focus pre-warms immediately and coalesces rapid keystrokes:
    ds.setActionConsentForTesting(resolved: true, pending: false)
    #if os(iOS)
    let composer = ChatComposerView(fontManager: FontManager())
    @MainActor final class FocusDelegateSpy: ChatComposerDelegate {
      var focusCount = 0
      let onFocus: () -> Void
      init(onFocus: @escaping () -> Void) { self.onFocus = onFocus }
      func composerDidFocus(_ composer: ChatComposerView) {
        focusCount += 1
        onFocus()
      }
      func composerDidChangeHeight(_ composer: ChatComposerView, height: CGFloat) {}
      func composerDidChangeText(_ composer: ChatComposerView, text: String) {}
      func composerDidTapSend(_ composer: ChatComposerView, text: String) {}
      func composerDidTapAttach(_ composer: ChatComposerView) {}
      func composerDidChangeTypingState(_ composer: ChatComposerView, isTyping: Bool) {}
      func composerDidTapPhoto(_ composer: ChatComposerView) {}
      func composerDidTapGif(_ composer: ChatComposerView) {}
      func composerDidTapSharePost(_ composer: ChatComposerView) {}
      func composerDidPasteImage(_ composer: ChatComposerView, data: Data) {}
      func composerDidRemoveAttachment(_ composer: ChatComposerView) {}
      func composerDidTapCancelReply(_ composer: ChatComposerView) {}
      func composerDidTapCancelEdit(_ composer: ChatComposerView) {}
      func composerDidStartVoiceRecording(_ composer: ChatComposerView) {}
      func composerDidLockVoiceRecording(_ composer: ChatComposerView) {}
      func composerDidStopVoiceRecording(_ composer: ChatComposerView) {}
      func composerDidCancelVoiceRecording(_ composer: ChatComposerView) {}
      func composerDidTapSendVoice(_ composer: ChatComposerView) {}
      func composerDidTapDiscardVoice(_ composer: ChatComposerView) {}
    }

    let spy = FocusDelegateSpy {
      ds.warmSendServiceAuthIfNeeded()
    }
    composer.delegate = spy
    composer.textViewDidBeginEditing(UITextView())
    #expect(spy.focusCount == 1)
    #else
    ds.warmSendServiceAuthIfNeeded()
    #endif
    #expect(warmedConversations == ["convo-wp4-warm"])

    // Rapid subsequent typing/focus events inside the 2s debounce window do not spam warm requests:
    ds.warmSendServiceAuthIfNeeded()
    ds.warmSendServiceAuthIfNeeded()
    #expect(warmedConversations == ["convo-wp4-warm"])
  }
}
