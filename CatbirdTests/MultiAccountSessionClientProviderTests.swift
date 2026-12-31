import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Multi-Account Session Client Provider")
struct MultiAccountSessionClientProviderTests {
  private let accountA = "did:plc:session-client-a"
  private let accountB = "did:plc:session-client-b"

  private actor ClientCounter {
    private var countsByDID: [String: Int] = [:]

    func increment(for did: String) -> Int {
      let next = countsByDID[did, default: 0] + 1
      countsByDID[did] = next
      return next
    }

    func count(for did: String) -> Int {
      countsByDID[did, default: 0]
    }
  }

  private actor SuspendedFactoryGate {
    private var startedContinuations: [CheckedContinuation<Void, Never>] = []
    private var releaseContinuations: [CheckedContinuation<ATProtoClient, Error>] = []
    private(set) var invocationCount = 0

    func waitForClient() async throws -> ATProtoClient {
      invocationCount += 1
      let waiters = startedContinuations
      startedContinuations.removeAll()
      for waiter in waiters {
        waiter.resume()
      }
      return try await withCheckedThrowingContinuation { continuation in
        releaseContinuations.append(continuation)
      }
    }

    func waitUntilStarted(count: Int = 1) async {
      while invocationCount < count {
        await withCheckedContinuation { continuation in
          startedContinuations.append(continuation)
        }
      }
    }

    func releaseAll(returning client: ATProtoClient) {
      let pending = releaseContinuations
      releaseContinuations.removeAll()
      for continuation in pending {
        continuation.resume(returning: client)
      }
    }
  }

  @Test("Caches pinned clients per DID, normalizes whitespace, and isolates invalidation")
  func cachesPerDIDAndIsolatesInvalidation() async throws {
    let baseURL = try #require(URL(string: "https://127.0.0.1"))
    let counter = ClientCounter()
    let provider = MultiAccountSessionClientProvider(
      activeClientLookup: { _ in nil },
      clientFactory: { did in
        _ = await counter.increment(for: did)
        return await ATProtoClient(baseURL: baseURL)
      }
    )

    let firstA = try await provider.client(for: accountA)
    let trimmedHitA = try await provider.client(for: "  \(accountA)\n")
    let firstB = try await provider.client(for: accountB)
    #expect(firstA === trimmedHitA)
    #expect(await counter.count(for: accountA) == 1)
    #expect(await counter.count(for: accountB) == 1)

    await provider.invalidate(accountDID: " \(accountA) ")

    let retainedB = try await provider.client(for: accountB)
    #expect(retainedB === firstB)
    #expect(await counter.count(for: accountB) == 1)

    let rebuiltA = try await provider.client(for: accountA)
    #expect(rebuiltA !== firstA)
    #expect(await counter.count(for: accountA) == 2)
  }

  @Test("Invalidating mid-flight rejects the stale bootstrap without caching it")
  func midFlightInvalidationRejectsStaleBootstrap() async throws {
    let baseURL = try #require(URL(string: "https://127.0.0.1"))
    let gate = SuspendedFactoryGate()
    let counter = ClientCounter()
    let provider = MultiAccountSessionClientProvider(
      activeClientLookup: { _ in nil },
      clientFactory: { did in
        let callNumber = await counter.increment(for: did)
        if callNumber == 1 {
          return try await gate.waitForClient()
        }
        return await ATProtoClient(baseURL: baseURL)
      }
    )

    let inFlightTask = Task {
      try await provider.client(for: accountA)
    }

    await gate.waitUntilStarted()
    await provider.invalidate(accountDID: accountA)

    let staleClient = await ATProtoClient(baseURL: baseURL)
    await gate.releaseAll(returning: staleClient)

    await #expect(throws: MultiAccountSessionError.accountUnavailable(did: accountA)) {
      _ = try await inFlightTask.value
    }

    let freshClient = try await provider.client(for: accountA)
    #expect(freshClient !== staleClient)
    #expect(await counter.count(for: accountA) == 2)
  }

  @Test("invalidateAll clears cached clients and rejects in-flight bootstraps")
  func invalidateAllClearsCacheAndRejectsInFlight() async throws {
    let baseURL = try #require(URL(string: "https://127.0.0.1"))
    let gate = SuspendedFactoryGate()
    let counter = ClientCounter()
    let provider = MultiAccountSessionClientProvider(
      activeClientLookup: { _ in nil },
      clientFactory: { did in
        let callNumber = await counter.increment(for: did)
        if did == accountA && callNumber == 1 {
          return try await gate.waitForClient()
        }
        return await ATProtoClient(baseURL: baseURL)
      }
    )

    let cachedB = try await provider.client(for: accountB)
    let inFlightA = Task {
      try await provider.client(for: accountA)
    }

    await gate.waitUntilStarted()
    await provider.invalidateAll()

    let staleClientA = await ATProtoClient(baseURL: baseURL)
    await gate.releaseAll(returning: staleClientA)

    await #expect(throws: MultiAccountSessionError.accountUnavailable(did: accountA)) {
      _ = try await inFlightA.value
    }

    let rebuiltB = try await provider.client(for: accountB)
    #expect(rebuiltB !== cachedB)
    #expect(await counter.count(for: accountB) == 2)
  }

  @Test("Active client lookup short-circuits before invoking the pinned client factory")
  func activeClientLookupBypassesFactory() async throws {
    let baseURL = try #require(URL(string: "https://127.0.0.1"))
    let activeClient = await ATProtoClient(baseURL: baseURL)
    let counter = ClientCounter()
    let provider = MultiAccountSessionClientProvider(
      activeClientLookup: { [accountA] did in
        did == accountA ? activeClient : nil
      },
      clientFactory: { did in
        _ = await counter.increment(for: did)
        return await ATProtoClient(baseURL: baseURL)
      }
    )

    let resolved = try await provider.client(for: accountA)
    #expect(resolved === activeClient)
    #expect(await counter.count(for: accountA) == 0)
  }

  @Test("Default initializer handles empty DIDs and falls back to injected factory when inactive")
  func defaultInitializerHandlesEmptyDIDAndFallback() async throws {
    let defaultProvider = MultiAccountSessionClientProvider()
    await #expect(throws: MultiAccountSessionError.accountUnavailable(did: "  ")) {
      _ = try await defaultProvider.client(for: "  ")
    }
    await defaultProvider.invalidate(accountDID: "  ")
    await defaultProvider.invalidateAll()

    let baseURL = try #require(URL(string: "https://127.0.0.1"))
    let counter = ClientCounter()
    let defaultLookupProvider = MultiAccountSessionClientProvider(
      clientFactory: { did in
        _ = await counter.increment(for: did)
        return await ATProtoClient(baseURL: baseURL)
      }
    )

    let unmatchedDID = "did:plc:default-lookup-unmatched"
    let client = try await defaultLookupProvider.client(for: unmatchedDID)
    let cached = try await defaultLookupProvider.client(for: unmatchedDID)
    #expect(client === cached)
    #expect(await counter.count(for: unmatchedDID) == 1)
  }
}
