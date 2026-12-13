import Foundation
import Testing

@testable import Catbird
@testable import Petrel

@Suite("Pinned standalone client isolation", .serialized)
struct PinnedStandaloneClientTests {
  private let accountA = "did:plc:pinnedtestaccounta000"
  private let accountB = "did:plc:pinnedtestaccountb000"
  private let missingAccount = "did:plc:pinnedtestmissing0000"
  private let gatewayOrigin = URL(string: "https://api.catbird.blue")!
  private let pdsURL = URL(string: "https://bsky.social")!

  private func makeOAuthConfig() -> OAuthConfig {
    OAuthConfig(
      clientId: "https://catbird.blue/client-metadata.json",
      redirectUri: "https://catbird.blue/oauth/callback",
      scope: "atproto"
    )
  }

  private func seedAccounts(
    namespace: String,
    sessionA: String = "00000000-0000-4000-8000-00000000001a",
    sessionB: String? = "00000000-0000-4000-8000-00000000001b"
  ) async throws -> KeychainStorage {
    let storage = KeychainStorage(namespace: namespace)
    try await storage.saveAccount(
      Account(did: accountA, handle: "alice.test", pdsURL: pdsURL),
      for: accountA
    )
    try await storage.saveAccount(
      Account(did: accountB, handle: "bob.test", pdsURL: pdsURL),
      for: accountB
    )
    try await storage.saveGatewaySession(sessionA, for: accountA)
    if let sessionB {
      try await storage.saveGatewaySession(sessionB, for: accountB)
    }
    try await storage.saveCurrentDID(accountA)
    return storage
  }

  @Test("NotificationManager and IntentClientProvider initialize standalone clients in pinned mode")
  func standaloneClientBuildersUsePinnedModeWithoutSwitching() throws {
    let testsURL = URL(fileURLWithPath: #filePath)
    let repositoryURL = testsURL.deletingLastPathComponent().deletingLastPathComponent()

    let notificationSource = try String(
      contentsOf: repositoryURL.appendingPathComponent(
        "Catbird/Features/Notifications/Services/NotificationManager.swift"
      ),
      encoding: .utf8
    )
    let intentSource = try String(
      contentsOf: repositoryURL.appendingPathComponent(
        "Catbird/AppIntents/Support/IntentClientProvider.swift"
      ),
      encoding: .utf8
    )

    #expect(notificationSource.contains("accountSelectionMode: .pinned(did: userDid)"))
    #expect(!notificationSource.contains("client.switchToAccount(did: userDid)"))

    #expect(intentSource.contains("accountSelectionMode: .pinned(did: did)"))
    #expect(!intentSource.contains("client.switchToAccount(did: did)"))
  }

  @Test("Pinned standalone client leaves Keychain currentDID and main continuity untouched")
  func pinnedStandaloneClientPreservesActiveAccountAndColdLaunch() async throws {
    let namespace = "blue.catbird.test.pinned.\(UUID().uuidString)"
    let storage = try await seedAccounts(namespace: namespace)
    let gatewayConfig = try CatbirdGatewayConfiguration.petrelGateway(origin: gatewayOrigin)

    let mainClient = try await ATProtoClient(
      oauthConfig: makeOAuthConfig(),
      namespace: namespace,
      authMode: .gateway(gatewayConfig)
    )
    let mainSnapshotBefore = await mainClient.authContinuitySnapshot()
    #expect(mainSnapshotBefore.did == accountA)

    let standaloneClient = try await ATProtoClient(
      oauthConfig: makeOAuthConfig(),
      namespace: namespace,
      authMode: .gateway(gatewayConfig),
      accountSelectionMode: .pinned(did: accountB)
    )
    #expect(await standaloneClient.getCurrentAccount()?.did == accountB)
    #expect(try await storage.getCurrentDID() == accountA)

    let mainSnapshotAfter = await mainClient.authContinuitySnapshot()
    #expect(mainSnapshotAfter == mainSnapshotBefore)

    let standaloneSnapshot = await standaloneClient.authContinuitySnapshot()
    #expect(standaloneSnapshot.did == accountB)

    let coldLaunchClient = try await ATProtoClient(
      oauthConfig: makeOAuthConfig(),
      namespace: namespace,
      authMode: .gateway(gatewayConfig)
    )
    #expect(await coldLaunchClient.getCurrentAccount()?.did == accountA)
  }

  @Test("Pinned standalone client rejects cross-account switch and missing account leaves currentDID intact")
  func pinnedStandaloneClientRejectsSwitchAndHandlesMissingAccount() async throws {
    let namespace = "blue.catbird.test.pinned.errors.\(UUID().uuidString)"
    let storage = try await seedAccounts(namespace: namespace)
    let gatewayConfig = try CatbirdGatewayConfiguration.petrelGateway(origin: gatewayOrigin)

    let pinnedClient = try await ATProtoClient(
      oauthConfig: makeOAuthConfig(),
      namespace: namespace,
      authMode: .gateway(gatewayConfig),
      accountSelectionMode: .pinned(did: accountB)
    )

    await #expect(
      throws: AccountError.pinnedAccountSwitchNotAllowed(
        pinnedDID: accountB,
        requestedDID: accountA
      )
    ) {
      try await pinnedClient.switchToAccount(did: accountA)
    }
    #expect(try await storage.getCurrentDID() == accountA)

    let missingClient = try await ATProtoClient(
      oauthConfig: makeOAuthConfig(),
      namespace: namespace,
      authMode: .gateway(gatewayConfig),
      accountSelectionMode: .pinned(did: missingAccount)
    )
    #expect(await missingClient.getCurrentAccount() == nil)
    #expect(try await storage.getCurrentDID() == accountA)
  }
}
