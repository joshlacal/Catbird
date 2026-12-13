import XCTest

@testable import Catbird

final class CopilotHistoryStoreTests: XCTestCase {
  private let accountOne = "did:plc:account-one"
  private let accountTwo = "did:plc:account-two"

  // MARK: - Tests

  func testSaveSameConversationIDUpdatesInsteadOfDuplicating() async throws {
    let suiteName = "CopilotHistoryStoreTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let store = CopilotHistoryStore(defaults: defaults)

    let conversationID = UUID()
    let initialTurn = CopilotStoredTurn(
      role: .user,
      text: "Hello",
      createdAt: Date(timeIntervalSince1970: 1_700_000_000)
    )
    let initialConversation = CopilotConversation(
      id: conversationID,
      accountDID: accountOne,
      context: .topic(name: "Swift", description: "Language", link: "https://swift.org"),
      turns: [initialTurn],
      updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
    )

    try await store.save(initialConversation)

    let updatedTurn = CopilotStoredTurn(
      role: .assistant,
      text: "Hi there!",
      createdAt: Date(timeIntervalSince1970: 1_700_000_100)
    )
    let updatedConversation = CopilotConversation(
      id: conversationID,
      accountDID: accountOne,
      context: .topic(name: "Swift", description: "Language", link: "https://swift.org"),
      turns: [initialTurn, updatedTurn],
      updatedAt: Date(timeIntervalSince1970: 1_700_000_100)
    )

    try await store.save(updatedConversation)

    let stored = try await store.conversations(for: accountOne)
    XCTAssertEqual(stored.count, 1)
    XCTAssertEqual(stored.first?.id, conversationID)
    XCTAssertEqual(stored.first?.turns.count, 2)
    XCTAssertEqual(stored.first?.turns.last?.text, "Hi there!")
    XCTAssertEqual(stored.first?.updatedAt, Date(timeIntervalSince1970: 1_700_000_100))
  }

  func testConversationsRemainAccountIsolated() async throws {
    let suiteName = "CopilotHistoryStoreTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let store = CopilotHistoryStore(defaults: defaults)

    let conversationOne = CopilotConversation(
      id: UUID(),
      accountDID: accountOne,
      context: .search(query: "Catbird"),
      turns: [
        CopilotStoredTurn(role: .user, text: "Search Catbird")
      ],
      updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
    )
    let conversationTwo = CopilotConversation(
      id: UUID(),
      accountDID: accountTwo,
      context: .profile(did: "did:plc:alice", handle: "alice.test", displayName: "Alice"),
      turns: [
        CopilotStoredTurn(role: .user, text: "Show profile")
      ],
      updatedAt: Date(timeIntervalSince1970: 1_700_000_050)
    )

    try await store.save(conversationOne)
    try await store.save(conversationTwo)

    let accountOneConversations = try await store.conversations(for: accountOne)
    let accountTwoConversations = try await store.conversations(for: accountTwo)

    XCTAssertEqual(accountOneConversations.count, 1)
    XCTAssertEqual(accountOneConversations.first?.id, conversationOne.id)
    XCTAssertEqual(accountOneConversations.first?.accountDID, accountOne)

    XCTAssertEqual(accountTwoConversations.count, 1)
    XCTAssertEqual(accountTwoConversations.first?.id, conversationTwo.id)
    XCTAssertEqual(accountTwoConversations.first?.accountDID, accountTwo)
  }

  func testDeleteConversationRemovesOnlyThatConversation() async throws {
    let suiteName = "CopilotHistoryStoreTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let store = CopilotHistoryStore(defaults: defaults)

    let conversationOne = CopilotConversation(
      id: UUID(),
      accountDID: accountOne,
      context: .topic(name: "Topic 1", description: nil, link: "https://example.com/1"),
      turns: [],
      updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
    )
    let conversationTwo = CopilotConversation(
      id: UUID(),
      accountDID: accountOne,
      context: .topic(name: "Topic 2", description: nil, link: "https://example.com/2"),
      turns: [],
      updatedAt: Date(timeIntervalSince1970: 1_700_000_100)
    )

    try await store.save(conversationOne)
    try await store.save(conversationTwo)

    try await store.delete(conversationID: conversationOne.id, accountDID: accountOne)

    let stored = try await store.conversations(for: accountOne)
    XCTAssertEqual(stored.count, 1)
    XCTAssertEqual(stored.first?.id, conversationTwo.id)
  }

  func testClearRemovesOnlySpecifiedAccount() async throws {
    let suiteName = "CopilotHistoryStoreTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let store = CopilotHistoryStore(defaults: defaults)

    let conversationOne = CopilotConversation(
      id: UUID(),
      accountDID: accountOne,
      context: .feed(uri: "at://did:plc:custom/feed/one", name: "Feed One"),
      turns: [],
      updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
    )
    let conversationTwo = CopilotConversation(
      id: UUID(),
      accountDID: accountTwo,
      context: .feed(uri: "at://did:plc:custom/feed/two", name: "Feed Two"),
      turns: [],
      updatedAt: Date(timeIntervalSince1970: 1_700_000_100)
    )

    try await store.save(conversationOne)
    try await store.save(conversationTwo)

    await store.clear(accountDID: accountOne)

    let accountOneConversations = try await store.conversations(for: accountOne)
    let accountTwoConversations = try await store.conversations(for: accountTwo)

    XCTAssertTrue(accountOneConversations.isEmpty)
    XCTAssertEqual(accountTwoConversations.count, 1)
    XCTAssertEqual(accountTwoConversations.first?.id, conversationTwo.id)
  }

  func testLatestConversationMatchingExactContextCanBeSelectedFromSortedResults() async throws {
    let suiteName = "CopilotHistoryStoreTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let store = CopilotHistoryStore(defaults: defaults)

    let matchingContext = CopilotContext.post(
      uri: "at://did:plc:alice/app.bsky.feed.post/100",
      cid: "bafytest100",
      authorDID: "did:plc:alice",
      text: "Hello test post"
    )
    let differentContext = CopilotContext.post(
      uri: "at://did:plc:bob/app.bsky.feed.post/200",
      cid: "bafytest200",
      authorDID: "did:plc:bob",
      text: "Different post"
    )

    let olderMatching = CopilotConversation(
      id: UUID(),
      accountDID: accountOne,
      context: matchingContext,
      turns: [CopilotStoredTurn(role: .user, text: "Older turn")],
      updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
    )
    let middleOther = CopilotConversation(
      id: UUID(),
      accountDID: accountOne,
      context: differentContext,
      turns: [CopilotStoredTurn(role: .user, text: "Other turn")],
      updatedAt: Date(timeIntervalSince1970: 1_700_000_500)
    )
    let newestMatching = CopilotConversation(
      id: UUID(),
      accountDID: accountOne,
      context: matchingContext,
      turns: [CopilotStoredTurn(role: .user, text: "Newest turn")],
      updatedAt: Date(timeIntervalSince1970: 1_700_001_000)
    )

    try await store.save(olderMatching)
    try await store.save(middleOther)
    try await store.save(newestMatching)

    let allConversations = try await store.conversations(for: accountOne)
    let selectedLatest = allConversations.first(where: { $0.context == matchingContext })

    XCTAssertEqual(selectedLatest?.id, newestMatching.id)
    XCTAssertEqual(selectedLatest?.updatedAt, newestMatching.updatedAt)
    XCTAssertEqual(selectedLatest?.turns.first?.text, "Newest turn")

    let nonExistentContext = CopilotContext.search(query: "nonexistent")
    let nonExistentMatch = allConversations.first(where: { $0.context == nonExistentContext })
    XCTAssertNil(nonExistentMatch)
  }

  func testCorruptStoredHistoryThrowsInsteadOfBecomingEmpty() async throws {
    let suiteName = "CopilotHistoryStoreTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let store = CopilotHistoryStore(defaults: defaults)

    let corruptData = Data("invalid-json".utf8)
    defaults.set(corruptData, forKey: "copilotHistory.v1.\(accountOne)")

    do {
      _ = try await store.conversations(for: accountOne)
      XCTFail("Expected conversations(for:) to throw for corrupt stored data")
    } catch {
      // Expected error
    }
  }

  func testLegacyPostHistoryIsReachableViaMatchesHistoryContextAndCanBeMigrated() async throws {
    let suiteName = "CopilotHistoryStoreTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let store = CopilotHistoryStore(defaults: defaults)

    let legacyContext = CopilotContext.post(
      uri: "at://did:plc:alice/app.bsky.feed.post/123",
      cid: nil,
      authorDID: "did:plc:alice",
      text: "Old text"
    )
    let liveContext = CopilotContext.post(
      uri: "at://did:plc:alice/app.bsky.feed.post/123",
      cid: "bafylivecid123",
      authorDID: "did:plc:alice",
      text: "Updated live post text"
    )

    let convID = UUID()
    let legacyConv = CopilotConversation(
      id: convID,
      accountDID: accountOne,
      context: legacyContext,
      turns: [
        CopilotStoredTurn(role: .user, text: "Explain this post"),
        CopilotStoredTurn(role: .assistant, text: "Here is the explanation")
      ],
      updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
    )

    try await store.save(legacyConv)

    let all = try await store.conversations(for: accountOne)
    let matching = all.filter { $0.context.matchesHistoryContext(liveContext) }

    XCTAssertEqual(matching.count, 1)
    let loaded = try XCTUnwrap(matching.first)
    XCTAssertEqual(loaded.id, convID)
    XCTAssertEqual(loaded.turns.count, 2)

    // Migrate to live context
    let migrated = CopilotConversation(
      id: loaded.id,
      accountDID: loaded.accountDID,
      context: liveContext,
      turns: loaded.turns,
      updatedAt: loaded.updatedAt
    )
    try await store.save(migrated)

    let updatedAll = try await store.conversations(for: accountOne)
    XCTAssertEqual(updatedAll.count, 1)
    let updatedConv = try XCTUnwrap(updatedAll.first)
    XCTAssertEqual(updatedConv.id, convID)
    XCTAssertEqual(updatedConv.context, liveContext)
  }

  func testGRDBSaveSearchFTS5ExcludesEvidenceJSONAndStripsEntityMarkers() async throws {
    let suiteName = "CopilotHistoryStoreTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("CopilotHistoryStoreTests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let store = CopilotHistoryStore(baseDirectory: tempDir, defaults: defaults)

    let evidence = CopilotEvidence(
      origin: "fetch_thread",
      text: #"{"raw":"UNIQUE_EVIDENCE_ONLY_TOKEN_9941"}"#,
      sources: [],
      wasTruncated: false
    )
    let conv = CopilotConversation(
      id: UUID(),
      accountDID: accountOne,
      context: .search(query: "Swift concurrency"),
      turns: [
        CopilotStoredTurn(role: .user, text: "Tell me about structured concurrency"),
        CopilotStoredTurn(
          role: .assistant,
          text: "Structured concurrency uses **TaskGroup** cleanly.\n\n[[catbird-entity:did:plc:abc123]]",
          route: .privateCloudCompute,
          evidence: [evidence]
        )
      ],
      updatedAt: Date(timeIntervalSince1970: 1_700_000_200)
    )
    try await store.save(conv)

    // Matches indexed assistant prose
    let matches = try await store.summaries(for: accountOne, filter: .search(query: "TaskGroup", kind: nil))
    XCTAssertEqual(matches.count, 1)
    XCTAssertEqual(matches.first?.id, conv.id)
    XCTAssertEqual(matches.first?.lastRoute, .privateCloudCompute)
    XCTAssertFalse(matches.first?.snippet.contains("catbird-entity") == true)

    // Must NOT match raw evidence-only tokens
    let evidenceMatches = try await store.summaries(
      for: accountOne,
      filter: .search(query: "UNIQUE_EVIDENCE_ONLY_TOKEN_9941", kind: nil)
    )
    XCTAssertTrue(evidenceMatches.isEmpty)

    // Must NOT index internal entity marker syntax
    let markerMatches = try await store.summaries(
      for: accountOne,
      filter: .search(query: "catbird-entity", kind: nil)
    )
    XCTAssertTrue(markerMatches.isEmpty)

    // Verify direct fetch by ID is account-scoped
    let loaded = try await store.conversation(id: conv.id, accountDID: accountOne)
    XCTAssertEqual(loaded?.id, conv.id)
    let wrongAccount = try await store.conversation(id: conv.id, accountDID: accountTwo)
    XCTAssertNil(wrongAccount)
  }

  func testLRUCapPrunesOldestBeyond200Conversations() async throws {
    let suiteName = "CopilotHistoryStoreTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("CopilotHistoryStoreTests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let store = CopilotHistoryStore(baseDirectory: tempDir, defaults: defaults)

    var ids: [UUID] = []
    for idx in 0..<205 {
      let id = UUID()
      ids.append(id)
      let conv = CopilotConversation(
        id: id,
        accountDID: accountOne,
        context: .search(query: "topic-\(idx)"),
        turns: [CopilotStoredTurn(role: .user, text: "Question \(idx)")],
        updatedAt: Date(timeIntervalSince1970: 1_700_000_000 + Double(idx))
      )
      try await store.save(conv)
    }

    let summaries = try await store.summaries(for: accountOne, filter: .all, limit: 250)
    XCTAssertEqual(summaries.count, 200)
    XCTAssertEqual(summaries.first?.id, ids.last)
    XCTAssertEqual(summaries.last?.id, ids[5])
    for evictedID in ids.prefix(5) {
      let loaded = try await store.conversation(id: evictedID, accountDID: accountOne)
      XCTAssertNil(loaded)
    }
  }

  func testSavePrunesEvidenceFromNonLatestTurnPairsOnly() async throws {
    let suiteName = "CopilotHistoryStoreTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("CopilotHistoryStoreTests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let store = CopilotHistoryStore(baseDirectory: tempDir, defaults: defaults)

    let ev1 = CopilotEvidence(origin: "read1", text: "Older evidence", sources: [], wasTruncated: false)
    let ev2 = CopilotEvidence(origin: "read2", text: "Latest evidence", sources: [], wasTruncated: false)
    let src1 = CopilotSource(label: "Source 1", uri: "https://example.com/1")
    let step1 = CopilotToolActivity(toolName: "search_posts", phase: .completed, label: "Found 4 posts", itemCount: 4)

    let conv = CopilotConversation(
      id: UUID(),
      accountDID: accountOne,
      context: .search(query: "pruning"),
      turns: [
        CopilotStoredTurn(role: .user, text: "First question", createdAt: Date(timeIntervalSince1970: 10)),
        CopilotStoredTurn(
          role: .assistant,
          text: "First answer",
          createdAt: Date(timeIntervalSince1970: 20),
          sources: [src1],
          evidence: [ev1],
          proposalOutcome: "Dismissed",
          researchSteps: [step1]
        ),
        CopilotStoredTurn(role: .user, text: "Follow-up question", createdAt: Date(timeIntervalSince1970: 30)),
        CopilotStoredTurn(
          role: .assistant,
          text: "Follow-up answer",
          createdAt: Date(timeIntervalSince1970: 40),
          evidence: [ev2]
        )
      ],
      updatedAt: Date(timeIntervalSince1970: 40)
    )
    try await store.save(conv)

    let reloadedOpt = try await store.conversation(id: conv.id, accountDID: accountOne)
    let reloaded = try XCTUnwrap(reloadedOpt)
    XCTAssertEqual(reloaded.turns.count, 4)
    XCTAssertNil(reloaded.turns[1].evidence)
    XCTAssertEqual(reloaded.turns[1].sources, [src1])
    XCTAssertEqual(reloaded.turns[1].proposalOutcome, "Dismissed")
    XCTAssertEqual(reloaded.turns[1].researchSteps, [step1])
    XCTAssertEqual(reloaded.turns[3].evidence, [ev2])
  }

  func testAtomicV1ToV2MigrationPreservesLegacyPostWithoutCIDAndRemovesV1OnlyOnSuccess() async throws {
    let suiteName = "CopilotHistoryStoreTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("CopilotHistoryStoreTests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let legacyContext = CopilotContext.post(
      uri: "at://did:plc:alice/app.bsky.feed.post/legacy99",
      cid: nil,
      authorDID: "did:plc:alice",
      text: "Legacy post"
    )
    let liveContext = CopilotContext.post(
      uri: "at://did:plc:alice/app.bsky.feed.post/legacy99",
      cid: "bafylive99",
      authorDID: "did:plc:alice",
      text: "Legacy post updated"
    )
    let legacyConv = CopilotConversation(
      id: UUID(),
      accountDID: accountOne,
      context: legacyContext,
      turns: [
        CopilotStoredTurn(role: .user, text: "Explain legacy post"),
        CopilotStoredTurn(role: .assistant, text: "Migrated cleanly into GRDB")
      ],
      updatedAt: Date(timeIntervalSince1970: 1_700_000_500)
    )
    let encoded = try JSONEncoder().encode([legacyConv])
    defaults.set(encoded, forKey: "copilotHistory.v1.\(accountOne)")

    let store = CopilotHistoryStore(baseDirectory: tempDir, defaults: defaults)
    let matching = try await store.summaries(for: accountOne, filter: .matchingContext(liveContext))
    XCTAssertEqual(matching.count, 1)
    XCTAssertEqual(matching.first?.id, legacyConv.id)
    XCTAssertTrue(defaults.bool(forKey: "copilotHistory.v2.migrated.\(accountOne)"))
    XCTAssertNil(defaults.data(forKey: "copilotHistory.v1.\(accountOne)"))

    // Second store instance pointing at same directory reads directly from GRDB
    let reopened = CopilotHistoryStore(baseDirectory: tempDir, defaults: defaults)
    let loaded = try await reopened.conversations(for: accountOne)
    XCTAssertEqual(loaded.count, 1)
    XCTAssertEqual(loaded.first?.id, legacyConv.id)
  }

  func testCorruptV1MigrationThrowsAndLeavesV1KeyIntactWithoutSettingSentinel() async throws {
    let suiteName = "CopilotHistoryStoreTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("CopilotHistoryStoreTests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let corruptData = Data("{not-valid-json".utf8)
    let v1Key = "copilotHistory.v1.\(accountOne)"
    let sentinelKey = "copilotHistory.v2.migrated.\(accountOne)"
    defaults.set(corruptData, forKey: v1Key)

    let store = CopilotHistoryStore(baseDirectory: tempDir, defaults: defaults)
    do {
      _ = try await store.summaries(for: accountOne, filter: .all)
      XCTFail("Expected corrupt v1 data to throw during migration")
    } catch {
      // Expected decoding failure
    }

    XCTAssertEqual(defaults.data(forKey: v1Key), corruptData)
    XCTAssertFalse(defaults.bool(forKey: sentinelKey))
  }

  func testLatestConversationReturnsNewestMatchingContextAndRespectsAccountIsolation() async throws {
    let suiteName = "CopilotHistoryStoreTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let store = CopilotHistoryStore(defaults: defaults)

    let matchingContext = CopilotContext.post(
      uri: "at://did:plc:alice/app.bsky.feed.post/300",
      cid: "bafytest300",
      authorDID: "did:plc:alice",
      text: "Matched post"
    )
    let differentContext = CopilotContext.post(
      uri: "at://did:plc:bob/app.bsky.feed.post/400",
      cid: "bafytest400",
      authorDID: "did:plc:bob",
      text: "Other post"
    )

    let olderMatching = CopilotConversation(
      id: UUID(), accountDID: accountOne, context: matchingContext,
      turns: [CopilotStoredTurn(role: .user, text: "Older turn")],
      updatedAt: Date(timeIntervalSince1970: 1_700_000_000)
    )
    let newestMatching = CopilotConversation(
      id: UUID(), accountDID: accountOne, context: matchingContext,
      turns: [
        CopilotStoredTurn(role: .user, text: "Newest question"),
        CopilotStoredTurn(role: .assistant, text: "Newest answer")
      ],
      updatedAt: Date(timeIntervalSince1970: 1_700_001_000)
    )
    let newerDifferent = CopilotConversation(
      id: UUID(), accountDID: accountOne, context: differentContext,
      turns: [CopilotStoredTurn(role: .user, text: "Different post turn")],
      updatedAt: Date(timeIntervalSince1970: 1_700_002_000)
    )

    try await store.save(olderMatching)
    try await store.save(newestMatching)
    try await store.save(newerDifferent)

    let latest = try await store.latestConversation(for: accountOne, matching: matchingContext)
    let foreignAccount = try await store.latestConversation(for: accountTwo, matching: matchingContext)
    let unmatched = try await store.latestConversation(for: accountOne, matching: .search(query: "missing"))
    let emptyAccount = try await store.latestConversation(for: "", matching: matchingContext)
    XCTAssertEqual(latest?.id, newestMatching.id)
    XCTAssertEqual(latest?.turns.map(\.text), ["Newest question", "Newest answer"])
    XCTAssertNil(foreignAccount)
    XCTAssertNil(unmatched)
    XCTAssertNil(emptyAccount)
  }

  func testLatestConversationMatchesLegacyPostWithoutCIDAndSkipsConflictingCID() async throws {
    let suiteName = "CopilotHistoryStoreTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let store = CopilotHistoryStore(defaults: defaults)

    let postURI = "at://did:plc:alice/app.bsky.feed.post/500"
    let legacyContext = CopilotContext.post(
      uri: postURI,
      cid: nil,
      authorDID: "did:plc:alice",
      text: "Legacy text"
    )
    let conflictingCIDContext = CopilotContext.post(
      uri: postURI,
      cid: "bafyconflicting",
      authorDID: "did:plc:alice",
      text: "Different CID text"
    )
    let liveContext = CopilotContext.post(
      uri: postURI,
      cid: "bafylive500",
      authorDID: "did:plc:alice",
      text: "Live text"
    )

    let legacyConv = CopilotConversation(
      id: UUID(),
      accountDID: accountOne,
      context: legacyContext,
      turns: [CopilotStoredTurn(role: .user, text: "Legacy turn")],
      updatedAt: Date(timeIntervalSince1970: 1_700_000_100)
    )
    let conflictingConv = CopilotConversation(
      id: UUID(),
      accountDID: accountOne,
      context: conflictingCIDContext,
      turns: [CopilotStoredTurn(role: .user, text: "Conflicting CID turn")],
      updatedAt: Date(timeIntervalSince1970: 1_700_000_500)
    )

    try await store.save(legacyConv)
    try await store.save(conflictingConv)

    let matched = try await store.latestConversation(for: accountOne, matching: liveContext)
    XCTAssertEqual(matched?.id, legacyConv.id)
    XCTAssertEqual(matched?.turns.first?.text, "Legacy turn")
  }

  func testLatestConversationTriggersV1MigrationForLegacyPost() async throws {
    let suiteName = "CopilotHistoryStoreTests.\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
    defer { defaults.removePersistentDomain(forName: suiteName) }
    let tempDir = FileManager.default.temporaryDirectory
      .appendingPathComponent("CopilotHistoryStoreTests-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }

    let legacyContext = CopilotContext.post(
      uri: "at://did:plc:alice/app.bsky.feed.post/legacy-latest",
      cid: nil,
      authorDID: "did:plc:alice",
      text: "Legacy post"
    )
    let liveContext = CopilotContext.post(
      uri: "at://did:plc:alice/app.bsky.feed.post/legacy-latest",
      cid: "bafylive-latest",
      authorDID: "did:plc:alice",
      text: "Live post"
    )
    let legacyConv = CopilotConversation(
      id: UUID(),
      accountDID: accountOne,
      context: legacyContext,
      turns: [CopilotStoredTurn(role: .user, text: "Migrated via latestConversation")],
      updatedAt: Date(timeIntervalSince1970: 1_700_000_900)
    )
    let encoded = try JSONEncoder().encode([legacyConv])
    defaults.set(encoded, forKey: "copilotHistory.v1.\(accountOne)")

    let store = CopilotHistoryStore(baseDirectory: tempDir, defaults: defaults)
    let loaded = try await store.latestConversation(for: accountOne, matching: liveContext)
    XCTAssertEqual(loaded?.id, legacyConv.id)
    XCTAssertEqual(loaded?.turns.first?.text, "Migrated via latestConversation")
    XCTAssertTrue(defaults.bool(forKey: "copilotHistory.v2.migrated.\(accountOne)"))
    XCTAssertNil(defaults.data(forKey: "copilotHistory.v1.\(accountOne)"))
  }
}
