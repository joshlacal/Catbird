import Foundation
import Testing

@testable import Catbird

@MainActor
struct AskCatbirdHistorySessionTests {
  private let account = "did:plc:fixture-a"
  private let context = CopilotContext.thread(anchorURI: "at://did:plc:a/app.bsky.feed.post/a")

  @Test("A suspended migration cannot publish history or an error into a replaced context")
  func migrationContextReplacement() async throws {
    for shouldFail in [false, true] {
      let session = makeSession()
      let identity = try #require(session.current)
      let gate = Suspension()
      var reads: [String] = []
      let store = makeStore(
        latestConversation: { did, _ in
          reads.append(did)
          return nil
        },
        save: { _ in try await gate.wait() })
      let conversation = CopilotConversation(id: identity.conversationID, accountDID: account, context: context)
      let task = Task {
        await session.perform(
          .save(conversation, isMigration: true), identity: identity,
          store: store, activeAccountDID: { account })
      }
      await gate.waitUntilSuspended()
      session.activate(accountDID: account, context: .search(query: "replacement"), conversationID: UUID())
      gate.resume(failing: shouldFail)
      expectSuppressed(await task.value)
      #expect(reads.isEmpty, "A stale migration must not even start a history read for the replacement context")
    }
  }

  @Test("A suspended deletion cannot reset a replacement account or conversation")
  func deletionAccountReplacement() async throws {
    let session = makeSession()
    let identity = try #require(session.current)
    let gate = Suspension()
    var activeAccount = account
    var mutations: [String] = []
    var reads: [String] = []
    let store = makeStore(
      latestConversation: { did, _ in
        reads.append(did)
        return nil
      },
      delete: { id, did in
        mutations.append("\(did)/\(id)")
        try await gate.wait()
      })
    let task = Task {
      await session.perform(
        .delete, identity: identity, store: store,
        activeAccountDID: { activeAccount })
    }
    await gate.waitUntilSuspended()
    activeAccount = "did:plc:fixture-b"
    session.activate(accountDID: activeAccount, context: context, conversationID: UUID())
    gate.resume()
    expectSuppressed(await task.value)
    #expect(mutations == ["\(account)/\(identity.conversationID)"])
    #expect(reads.isEmpty)
  }

  @Test("A suspended load cannot publish into a replaced conversation")
  func staleHistoryLoad() async throws {
    let session = makeSession()
    let identity = try #require(session.current)
    let gate = Suspension()
    var reads: [(String, CopilotContext)] = []
    let old = CopilotConversation(id: identity.conversationID, accountDID: account, context: context)
    let store = makeStore(latestConversation: { did, targetContext in
      reads.append((did, targetContext))
      try await gate.wait()
      return old
    })
    let task = Task {
      await session.perform(
        .load, identity: identity, store: store,
        activeAccountDID: { account })
    }
    await gate.waitUntilSuspended()
    session.activate(accountDID: account, context: context, conversationID: UUID())
    gate.resume()
    expectSuppressed(await task.value)
    #expect(reads.count == 1)
    #expect(reads.first?.0 == account)
    #expect(reads.first?.1 == context)
  }

  @Test("Cancellation suppresses a successful save and a delayed load failure")
  func cancelledCompletions() async throws {
    for saving in [false, true] {
      let session = makeSession()
      let identity = try #require(session.current)
      let gate = Suspension()
      let old = CopilotConversation(id: identity.conversationID, accountDID: account, context: context)
      let store = makeStore(
        latestConversation: { _, _ in
          if !saving { try await gate.wait() }
          return nil
        },
        save: { _ in try await gate.wait() })
      let operation: AskCatbirdHistorySession.Operation = saving ? .save(old, isMigration: false) : .load
      let task = Task {
        await session.perform(
          operation, identity: identity, store: store,
          activeAccountDID: { account })
      }
      await gate.waitUntilSuspended()
      task.cancel()
      gate.resume(failing: !saving)
      expectSuppressed(await task.value)
    }
  }

  @Test("Clear cannot reset a new conversation after its store suspension")
  func staleClear() async throws {
    let session = makeSession()
    let identity = try #require(session.current)
    let gate = Suspension()
    let store = makeStore(clear: { _ in try? await gate.wait() })
    let task = Task {
      await session.perform(
        .clear, identity: identity, store: store,
        activeAccountDID: { account })
    }
    await gate.waitUntilSuspended()
    session.activate(accountDID: account, context: context, conversationID: UUID())
    gate.resume()
    expectSuppressed(await task.value)
  }

  @Test("Mutations perform zero follow-up reads and compute resetConversation accurately")
  func mutationsPerformZeroReads() async throws {
    let session = makeSession()
    let identity = try #require(session.current)
    let conversation = CopilotConversation(id: identity.conversationID, accountDID: account, context: context)
    var readCount = 0
    let store = makeStore(latestConversation: { _, _ in
      readCount += 1
      return conversation
    })

    let cases: [(AskCatbirdHistorySession.Operation, Bool)] = [
      (.save(conversation, isMigration: false), false),
      (.deleteConversation(UUID()), false),
      (.deleteConversation(identity.conversationID), true),
      (.delete, true),
      (.clear, true)
    ]
    for (operation, expectedReset) in cases {
      let outcome = await session.perform(
        operation, identity: identity, store: store, activeAccountDID: { account })
      guard case .mutated(let reset) = outcome else {
        Issue.record("Expected .mutated outcome")
        return
      }
      #expect(reset == expectedReset)
    }

    #expect(readCount == 0)
  }

  @Test("Load calls latestConversation once and enforces account and context matching")
  func loadEnforcesAccountAndContextMatching() async throws {
    let postURI = "at://did:plc:alice/app.bsky.feed.post/77"
    let livePost = CopilotContext.post(uri: postURI, cid: "bafylive77", authorDID: "did:plc:alice", text: "Live")
    let legacyPost = CopilotContext.post(uri: postURI, cid: nil, authorDID: "did:plc:alice", text: "Legacy")

    let session = AskCatbirdHistorySession()
    session.activate(accountDID: account, context: livePost, conversationID: UUID())
    let identity = try #require(session.current)

    let legacyMatch = CopilotConversation(accountDID: account, context: legacyPost)
    let foreignAccount = CopilotConversation(accountDID: "did:plc:other", context: livePost)
    let mismatchedContext = CopilotConversation(accountDID: account, context: .search(query: "unrelated"))

    var returnedConversation: CopilotConversation? = legacyMatch
    var readCount = 0
    let store = makeStore(latestConversation: { _, _ in
      readCount += 1
      return returnedConversation
    })

    let matchedOutcome = await session.perform(.load, identity: identity, store: store, activeAccountDID: { account })
    guard case .loaded(let loaded?) = matchedOutcome else {
      Issue.record("Expected .loaded with legacy post match")
      return
    }
    #expect(loaded.id == legacyMatch.id)
    #expect(readCount == 1)

    returnedConversation = foreignAccount
    let foreignOutcome = await session.perform(.load, identity: identity, store: store, activeAccountDID: { account })
    guard case .loaded(nil) = foreignOutcome else {
      Issue.record("Expected .loaded(nil) for foreign account conversation")
      return
    }

    returnedConversation = mismatchedContext
    let mismatchOutcome = await session.perform(.load, identity: identity, store: store, activeAccountDID: { account })
    guard case .loaded(nil) = mismatchOutcome else {
      Issue.record("Expected .loaded(nil) for mismatched context conversation")
      return
    }
  }

  @Test("loadSummaries returns account-scoped search matches and suppresses stale completions")
  func loadSummariesSearchAndStaleSuppression() async throws {
    let session = makeSession()
    let identity = try #require(session.current)
    let mine = makeSummary(
      title: "Swift concurrency question", snippet: "Actors isolate mutable state")
    let foreign = makeSummary(
      accountDID: "did:plc:other", title: "Foreign Swift thread",
      snippet: "Should never leak", lastRoute: .onDevice)

    var recordedFilters: [CopilotHistoryFilter] = []
    let store = makeStore(summaries: { _, filter in
      recordedFilters.append(filter)
      return [mine, foreign]
    })

    let filter = CopilotHistoryFilter.search(query: "Swift", kind: .thread)
    let outcome = await session.perform(
      .loadSummaries(filter), identity: identity, store: store, activeAccountDID: { account })
    guard case .summaries(let results) = outcome else {
      Issue.record("Expected .summaries outcome")
      return
    }
    #expect(recordedFilters == [filter])
    #expect(results.map(\.id) == [mine.id])

    // Verify stale suppression on invalidate() and account switch.
    let gate = Suspension()
    var activeAccount = account
    let slowStore = makeStore(summaries: { _, _ in
      try await gate.wait()
      return [mine]
    })
    let task = Task {
      await session.perform(
        .loadSummaries(.all), identity: identity, store: slowStore, activeAccountDID: { activeAccount })
    }
    await gate.waitUntilSuspended()
    activeAccount = "did:plc:switched"
    session.invalidate()
    gate.resume()
    expectSuppressed(await task.value)
  }

  @Test("openConversation returns full conversation and rejects mismatched accountDID")
  func openConversationAccountFence() async throws {
    let session = makeSession()
    let identity = try #require(session.current)
    let ownedID = UUID()
    let owned = CopilotConversation(
      id: ownedID,
      accountDID: account,
      context: .search(query: "atproto"),
      turns: [
        CopilotStoredTurn(id: UUID(), role: .user, text: "What is ATProto?", createdAt: Date()),
        CopilotStoredTurn(
          id: UUID(), role: .assistant, text: "An open social protocol.", createdAt: Date(), route: .privateCloudCompute
        )
      ]
    )
    let foreignID = UUID()
    let foreign = CopilotConversation(id: foreignID, accountDID: "did:plc:other", context: context)

    let store = makeStore(conversation: { id, _ in
      if id == ownedID { return owned }
      if id == foreignID { return foreign }
      return nil
    })

    let okOutcome = await session.perform(
      .openConversation(ownedID), identity: identity, store: store, activeAccountDID: { account })
    guard case .opened(let loaded?) = okOutcome else {
      Issue.record("Expected .opened with owned conversation")
      return
    }
    #expect(loaded.id == ownedID)
    #expect(loaded.turns.count == 2)

    let rejectedOutcome = await session.perform(
      .openConversation(foreignID), identity: identity, store: store, activeAccountDID: { account })
    guard case .failed(let message) = rejectedOutcome else {
      Issue.record("Expected .failed when stored conversation belongs to another account")
      return
    }
    #expect(message.localizedCaseInsensitiveContains("different account"))
  }

  @Test("History browser category filter visibility, recency sections, and general row icon")
  func historyBrowserPresentationRules() {
    let now = Date(timeIntervalSince1970: 1_750_000_000)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!

    func summary(_ kind: CopilotContextKind, offsetDays: Int = 0) -> CopilotConversationSummary {
      makeSummary(
        kind: kind, contextTitle: kind.rawValue,
        updatedAt: now.addingTimeInterval(TimeInterval(-offsetDays * 86_400)))
    }

    // Fewer than 6 chats -> filter chips hidden even across multiple categories.
    let fiveMixed = [summary(.general), summary(.thread), summary(.profile), summary(.feed), summary(.post)]
    #expect(!AskCatbirdHistoryCategory.shouldShowFilterRow(for: fiveMixed))

    // 6+ chats in a single category -> filter chips hidden.
    let sixSameCategory = (0..<6).map { _ in summary(.post) }
    #expect(!AskCatbirdHistoryCategory.shouldShowFilterRow(for: sixSameCategory))

    // 6+ chats spanning >1 category -> filter chips shown.
    let sixMixed = (0..<5).map { _ in summary(.post) } + [summary(.profile)]
    #expect(AskCatbirdHistoryCategory.shouldShowFilterRow(for: sixMixed))

    // General rows use text.bubble, never sparkles.
    #expect(AskCatbirdHistoryRowPresentation.symbol(for: .general) == "text.bubble")
    #expect(AskCatbirdHistoryRowPresentation.symbol(for: .general) != "sparkles")

    // Recency bucketing.
    #expect(AskCatbirdHistoryRecencySection.section(for: now, relativeTo: now, calendar: calendar) == .today)
    #expect(
      AskCatbirdHistoryRecencySection.section(for: now.addingTimeInterval(-86_400), relativeTo: now, calendar: calendar)
        == .yesterday)
    #expect(
      AskCatbirdHistoryRecencySection.section(
        for: now.addingTimeInterval(-4 * 86_400), relativeTo: now, calendar: calendar) == .previous7Days)
    #expect(
      AskCatbirdHistoryRecencySection.section(
        for: now.addingTimeInterval(-14 * 86_400), relativeTo: now, calendar: calendar) == .earlier)
  }

  private func makeSession() -> AskCatbirdHistorySession {
    let session = AskCatbirdHistorySession()
    session.activate(accountDID: account, context: context, conversationID: UUID())
    return session
  }

  private func makeSummary(
    accountDID: String? = nil, kind: CopilotContextKind = .thread, contextTitle: String = "Thread",
    title: String = "Title", snippet: String = "Snippet",
    lastRoute: CopilotExecutionRoute? = .privateCloudCompute, updatedAt: Date = Date()
  ) -> CopilotConversationSummary {
    CopilotConversationSummary(
      id: UUID(), accountDID: accountDID ?? account, contextKind: kind, contextTitle: contextTitle,
      title: title, snippet: snippet, turnCount: 2, lastRoute: lastRoute, updatedAt: updatedAt)
  }

  private func makeStore(
    latestConversation: (@Sendable (String, CopilotContext) async throws -> CopilotConversation?)? = nil,
    save: (@Sendable (CopilotConversation) async throws -> Void)? = nil,
    delete: (@Sendable (UUID, String) async throws -> Void)? = nil,
    clear: (@Sendable (String) async throws -> Void)? = nil,
    summaries: (@Sendable (String, CopilotHistoryFilter) async throws -> [CopilotConversationSummary])? = nil,
    conversation: (@Sendable (UUID, String) async throws -> CopilotConversation?)? = nil
  ) -> AskCatbirdHistorySession.Store {
    AskCatbirdHistorySession.Store(
      latestConversation: latestConversation ?? { _, _ in nil }, save: save ?? { _ in },
      delete: delete ?? { _, _ in }, clear: clear ?? { _ in },
      summaries: summaries ?? { _, _ in [] }, conversation: conversation ?? { _, _ in nil })
  }

  private func expectSuppressed(_ outcome: AskCatbirdHistorySession.Outcome?) {
    if case nil = outcome {} else { Issue.record("Stale operation returned a UI publication or reset") }
  }

  @MainActor
  private final class Suspension {
    enum Failure: Error { case expected }
    private var pending: CheckedContinuation<Void, any Error>?
    private var started: CheckedContinuation<Void, Never>?
    func wait() async throws {
      try await withCheckedThrowingContinuation { continuation in
        pending = continuation
        started?.resume()
        started = nil
      }
    }
    func waitUntilSuspended() async {
      if pending != nil { return }
      await withCheckedContinuation { started = $0 }
    }
    func resume(failing: Bool = false) {
      if failing { pending?.resume(throwing: Failure.expected) } else { pending?.resume() }
      pending = nil
    }
  }
}
