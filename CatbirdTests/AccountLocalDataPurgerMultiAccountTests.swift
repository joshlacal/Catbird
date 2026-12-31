import Foundation
import Petrel
import Testing

@testable import Catbird

/// Multi-account session clients and isolated cross-account engagement caches must be
/// evicted on every account-departure scope while keeping sibling accounts untouched.
@Suite("Account local data multi-account purge", .serialized)
struct AccountLocalDataPurgerMultiAccountTests {
  private let accountA = "did:plc:purge-multi-account-a"
  private let accountB = "did:plc:purge-multi-account-b"
  private let postURI = "at://did:plc:author1/app.bsky.feed.post/3kpost1"

  private actor ClientFactoryCounter {
    private var countsByDID: [String: Int] = [:]

    func record(did: String) {
      countsByDID[did, default: 0] += 1
    }

    func count(for did: String) -> Int {
      countsByDID[did, default: 0]
    }
  }

  private final class Fixture {
    let directory: URL
    let suiteName: String
    let defaults: UserDefaults
    let copilot: CopilotHistoryStore
    let profiles: Catbird.ProfileCacheDatabase
    let images: MLSImageCache
    let avatars: ChatAvatarStore
    let outboxQueueURL: URL
    let factoryCounter: ClientFactoryCounter
    let sessionClients: MultiAccountSessionClientProvider
    let engagementStore: IsolatedCrossAccountEngagementStore

    init() throws {
      directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("AccountLocalDataPurgerMultiAccountTests-\(UUID().uuidString)", isDirectory: true)
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      suiteName = "AccountLocalDataPurgerMultiAccountTests.\(UUID().uuidString)"
      defaults = try #require(UserDefaults(suiteName: suiteName))
      copilot = CopilotHistoryStore(
        baseDirectory: directory.appendingPathComponent("CopilotHistory", isDirectory: true),
        defaults: defaults
      )
      profiles = Catbird.ProfileCacheDatabase(databaseURL: directory.appendingPathComponent("profile_cache.db"))
      images = MLSImageCache(baseCacheDir: directory.appendingPathComponent("mls-images", isDirectory: true))
      avatars = ChatAvatarStore(container: directory) { _ in Data() }
      outboxQueueURL = directory.appendingPathComponent("composer_outbox.json")

      let counter = ClientFactoryCounter()
      let baseURL = try #require(URL(string: "https://127.0.0.1"))
      factoryCounter = counter
      sessionClients = MultiAccountSessionClientProvider(
        activeClientLookup: { _ in nil },
        clientFactory: { did in
          await counter.record(did: did)
          return await ATProtoClient(baseURL: baseURL)
        }
      )
      engagementStore = IsolatedCrossAccountEngagementStore()
    }

    func purge(_ accountDID: String, scope: AccountLocalDataPurgeScope) async {
      let outbox = await MainActor.run { ComposerOutbox(queueURL: outboxQueueURL) }
      await AccountLocalDataPurger.purge(
        accountDID: accountDID,
        scope: scope,
        copilotHistory: copilot,
        profileCache: profiles,
        imageCache: images,
        chatAvatars: avatars,
        multiAccountSessionClients: sessionClients,
        crossAccountEngagementStore: engagementStore,
        defaults: defaults,
        composerOutbox: outbox,
        cleanupOutboxMedia: { _ in },
        refreshBackgroundTasks: {},
        deleteSiriInteractions: { _ in }
      )
    }

    deinit {
      defaults.removePersistentDomain(forName: suiteName)
      try? FileManager.default.removeItem(at: directory)
    }
  }

  private func verifyMultiAccountEviction(scope: AccountLocalDataPurgeScope) async throws {
    let fixture = try Fixture()
    let likeURIA = try ATProtocolURI(uriString: "at://\(accountA)/app.bsky.feed.like/rkeyA")
    let likeURIB = try ATProtocolURI(uriString: "at://\(accountB)/app.bsky.feed.like/rkeyB")

    let initialClientA = try await fixture.sessionClients.client(for: accountA)
    let initialClientB = try await fixture.sessionClients.client(for: accountB)
    await fixture.engagementStore.setEngagement(
      CrossAccountViewerEngagement(likeURI: likeURIA, repostURI: nil),
      for: accountA,
      postURI: postURI
    )
    await fixture.engagementStore.setEngagement(
      CrossAccountViewerEngagement(likeURI: likeURIB, repostURI: nil),
      for: accountB,
      postURI: postURI
    )

    await fixture.purge(accountA, scope: scope)

    #expect(await fixture.engagementStore.engagement(for: accountA, postURI: postURI) == nil)
    #expect(await fixture.engagementStore.engagement(for: accountB, postURI: postURI)?.likeURI == likeURIB)

    let retainedClientB = try await fixture.sessionClients.client(for: accountB)
    #expect(retainedClientB === initialClientB)
    #expect(await fixture.factoryCounter.count(for: accountB) == 1)

    let rebuiltClientA = try await fixture.sessionClients.client(for: accountA)
    #expect(rebuiltClientA !== initialClientA)
    #expect(await fixture.factoryCounter.count(for: accountA) == 2)
  }

  @Test("Rebuildable-caches purge evicts departed account's pinned client and engagement history only")
  func rebuildableCachesPurgeEvictsMultiAccountCaches() async throws {
    try await verifyMultiAccountEviction(scope: .rebuildableCachesOnly)
  }

  @Test("Full purge evicts departed account's pinned client and engagement history only")
  func fullPurgeEvictsMultiAccountCaches() async throws {
    try await verifyMultiAccountEviction(scope: .allLocalData)
  }

  @Test("All account-departure paths purge multi-account caches and logout invalidates post-auth")
  func departurePathsEvictMultiAccountCaches() throws {
    let purgerSource = try sourceFile("Catbird/Core/Services/AccountLocalDataPurger.swift")
    let purgerBody = try #require(functionBody("static func purge(", in: purgerSource))
    let allLocalDataBranch = try #require(purgerBody.range(of: "if scope == .allLocalData"))
    let rebuildablePhase = String(purgerBody[..<allLocalDataBranch.lowerBound])
    #expect(rebuildablePhase.contains("multiAccountSessionClients.invalidate(accountDID: accountDID)"))
    #expect(rebuildablePhase.contains("crossAccountEngagementStore.clear(accountDID: accountDID)"))

    let managerSource = try sourceFile("Catbird/Core/State/AppStateManager.swift")
    let logoutBody = try #require(
      functionBody("func logout(isManual: Bool = true, erasingChats: Bool = false) async", in: managerSource)
    )
    #expect(logoutBody.contains("AccountLocalDataPurger.purge(accountDID: currentUserDID, scope: .allLocalData)"))
    let authLogoutRange = try #require(logoutBody.range(of: "await authManager.logout(isManual: isManual)"))
    let postAuthLogout = String(logoutBody[authLogoutRange.upperBound...])
    #expect(postAuthLogout.contains("MultiAccountSessionClientProvider.shared.invalidate(accountDID: loggingOutDID)"))

    let retireBody = try #require(
      functionBody("private func retireSessionEndedAccount(_ did: String) async", in: managerSource)
    )
    #expect(retireBody.contains("AccountLocalDataPurger.purge(accountDID: did, scope: .rebuildableCachesOnly)"))

    let removeBody = try #require(
      functionBody("func removeAccount(_ userDID: String, erasingChats: Bool = false) async throws", in: managerSource)
    )
    #expect(removeBody.contains("AccountLocalDataPurger.purge(accountDID: userDID, scope: purgeScope)"))

    let deletionSource = try sourceFile("Catbird/Features/Settings/Models/AccountDeletionFlow.swift")
    let deletionBody = try #require(
      functionBody("private static func purgeFilesystemData(forDID did: String) async", in: deletionSource)
    )
    #expect(deletionBody.contains("AccountLocalDataPurger.purge(accountDID: did, scope: .allLocalData)"))
  }

  private func sourceFile(_ relativePath: String) throws -> String {
    let repositoryRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    return try String(contentsOf: repositoryRoot.appendingPathComponent(relativePath), encoding: .utf8)
  }

  private func functionBody(_ signature: String, in source: String) -> String? {
    guard let signatureRange = source.range(of: signature),
      let bodyStart = source[signatureRange.upperBound...].firstIndex(of: "{")
    else { return nil }
    var depth = 0
    var index = bodyStart
    while index < source.endIndex {
      switch source[index] {
      case "{": depth += 1
      case "}":
        depth -= 1
        if depth == 0 { return String(source[bodyStart...index]) }
      default: break
      }
      index = source.index(after: index)
    }
    return nil
  }
}
