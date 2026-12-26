import CatbirdMLS
import CatbirdMLSCore
import Foundation
import SwiftData
import Testing
import os

@testable import Catbird

private final class PreflightPDSMockURLProtocol: URLProtocol {
  nonisolated(unsafe) static var handler: ((URLRequest, Data) throws -> (Int, Data))?

  override static func canInit(with request: URLRequest) -> Bool { true }
  override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let handler = Self.handler else {
      client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
      return
    }
    do {
      let (status, responseData) = try handler(request, request.httpBody ?? Data())
      let response = HTTPURLResponse(
        url: request.url ?? URL(string: "https://pds.example")!,
        statusCode: status,
        httpVersion: "HTTP/1.1",
        headerFields: ["Content-Type": "application/json"]
      )!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: responseData)
      client?.urlProtocolDidFinishLoading(self)
    } catch {
      client?.urlProtocol(self, didFailWithError: error)
    }
  }

  override func stopLoading() {}
}

private final class PreflightInMemoryPendingErasureStore: PendingLabyrinthErasureStoring {
  private let lock = OSAllocatedUnfairLock(initialState: [String: LabyrinthErasureCapability]())
  func save(_ capability: LabyrinthErasureCapability) throws {
    lock.withLock { $0[capability.accountDid] = capability }
  }
  func loadAll() -> [LabyrinthErasureCapability] { lock.withLock { Array($0.values) } }
  func remove(forAccountDid accountDid: String) { lock.withLock { $0.removeValue(forKey: accountDid) } }
}

extension PreflightInMemoryPendingErasureStore: @unchecked Sendable {}

private struct HostedDeletionHarness {
  let did: String
  let root: URL
  let settings: ExperimentalSettings
  let pendingStore: PreflightInMemoryPendingErasureStore
  let recorded: OSAllocatedUnfairLock<[String]>
  let directClient: PDSDirectDeletionClient
}

private enum PreflightTestSupport {
  static let pdsURL = URL(string: "https://morel.us-east.host.bsky.network")!

  static func makeIsolatedExperimentalSettings() -> ExperimentalSettings {
    let suiteID = UUID().uuidString.lowercased()
    let appGroup = UserDefaults(suiteName: "catbird.test.appgroup.\(suiteID)")!
    let standard = UserDefaults(suiteName: "catbird.test.standard.\(suiteID)")!
    return ExperimentalSettings(
      appGroupDefaults: appGroup,
      standardDefaults: standard,
      hashAccountDID: { did in "hash-\(did)" }
    )
  }

  static func makeTempStorageRoot(prefix: String) throws -> URL {
    let fileManager = FileManager.default
    let root = fileManager.temporaryDirectory.appendingPathComponent(
      "\(prefix)-\(UUID().uuidString)",
      isDirectory: true
    )
    try fileManager.createDirectory(at: root, withIntermediateDirectories: true)
    return root
  }

  @MainActor
  static func withHostedDeletionHarness(
    prefix: String,
    body: (HostedDeletionHarness) async throws -> Void
  ) async throws {
    let root = try makeTempStorageRoot(prefix: prefix)
    defer { try? FileManager.default.removeItem(at: root) }

    let recorded = OSAllocatedUnfairLock(initialState: [String]())
    PreflightPDSMockURLProtocol.handler = { request, _ in
      switch request.url?.path ?? "" {
      case "/xrpc/com.atproto.server.createSession":
        recorded.withLock { $0.append("createSession") }
        return (200, Data(#"{"accessJwt":"ephemeral-pds-jwt"}"#.utf8))
      case "/xrpc/com.atproto.server.deleteAccount":
        recorded.withLock { $0.append("deleteAccount") }
        return (200, Data())
      default:
        return (404, Data())
      }
    }
    let config = URLSessionConfiguration.ephemeral
    config.httpCookieStorage = nil
    config.urlCache = nil
    config.urlCredentialStorage = nil
    config.protocolClasses = [PreflightPDSMockURLProtocol.self]
    let mockSession = URLSession(configuration: config)
    defer {
      mockSession.finishTasksAndInvalidate()
      PreflightPDSMockURLProtocol.handler = nil
    }

    let harness = HostedDeletionHarness(
      did: "did:plc:\(prefix)-\(UUID().uuidString.lowercased())",
      root: root,
      settings: makeIsolatedExperimentalSettings(),
      pendingStore: PreflightInMemoryPendingErasureStore(),
      recorded: recorded,
      directClient: AccountDeletionRedirectTestURLProtocol.makeClient(session: mockSession)
    )
    try await body(harness)
  }

  @MainActor
  static func makeInMemoryModelContext(seedingDID did: String) throws -> ModelContext {
    let schema = Schema([AppSettingsModel.self, Preferences.self, DraftPost.self])
    let container = try ModelContainer(
      for: schema,
      configurations: [ModelConfiguration(isStoredInMemoryOnly: true)]
    )
    let context = ModelContext(container)
    context.insert(AppSettingsModel(accountDID: did))
    try context.save()
    return context
  }

  @MainActor
  static func settingsCount(forDID did: String, in context: ModelContext) throws -> Int {
    try context.fetch(
      FetchDescriptor<AppSettingsModel>(predicate: #Predicate { $0.id == "app_settings_\(did)" })
    ).count
  }
}

@Suite("Account deletion chat enrollment preflight", .serialized)
struct AccountDeletionPreflightTests {
  @Test("Verified unenrolled accounts skip remote erasure steps in HostedAccountDeletionSequence")
  @MainActor
  func unenrolledAccountSkipsRemoteErasureSteps() async throws {
    var events: [String] = []

    let outcome = try await HostedAccountDeletionSequence.run(
      password: "password",
      confirmationToken: "AB123-CD456",
      requiresRemoteErasure: false,
      authenticateHostedAccount: {
        events.append("authenticate")
        return "jwt"
      },
      prepareRemoteErasure: { () async throws -> String? in
        events.append("prepare-remote")
        return "should-not-mint"
      },
      revokeRemoteErasure: { cap in events.append("revoke-\(cap)") },
      eraseCircles: { events.append("erase-circles") },
      deleteHostedAccount: { session, token in
        #expect(session == "jwt")
        events.append("delete-\(token)")
      },
      persistPendingErasure: { cap in events.append("persist-\(cap)") },
      eraseRemoteEncryptedData: { cap in events.append("erase-remote-\(cap)") },
      clearPendingErasure: { cap in events.append("clear-\(cap)") },
      eraseRemainingLocalData: { events.append("erase-local") }
    )

    #expect(outcome == .completed)
    #expect(events == ["authenticate", "erase-circles", "delete-AB123-CD456", "erase-local"])
  }

  @Test("Preflight classifies remote and local chat enrollment states accurately")
  @MainActor
  func chatEnrollmentPreflightClassification() async throws {
    let did = "did:plc:preflight-classify-\(UUID().uuidString.lowercased())"
    let settings = PreflightTestSupport.makeIsolatedExperimentalSettings()

    let notEnrolled = await AccountDeletionCoordinator.resolveChatEnrollmentPreflight(
      forDID: did, experimentalSettings: settings,
      hasLocalMLSArtifactsCheck: { _, _ in false }, remoteDeviceCountLookup: { _ in 0 }
    )
    #expect(notEnrolled == .notEnrolled)

    let remoteDevicePresent = await AccountDeletionCoordinator.resolveChatEnrollmentPreflight(
      forDID: did, experimentalSettings: settings,
      hasLocalMLSArtifactsCheck: { _, _ in false }, remoteDeviceCountLookup: { _ in 1 }
    )
    #expect(remoteDevicePresent == .requiresDeviceApproval)

    let offlineUnavailable = await AccountDeletionCoordinator.resolveChatEnrollmentPreflight(
      forDID: did, experimentalSettings: settings,
      hasLocalMLSArtifactsCheck: { _, _ in false },
      remoteDeviceCountLookup: { _ in throw URLError(.notConnectedToInternet) }
    )
    #expect(offlineUnavailable == .verificationUnavailable)

    let partialLocalArtifacts = await AccountDeletionCoordinator.resolveChatEnrollmentPreflight(
      forDID: did, experimentalSettings: settings,
      hasLocalMLSArtifactsCheck: { _, _ in true }, remoteDeviceCountLookup: { _ in 0 }
    )
    #expect(partialLocalArtifacts == .requiresDeviceApproval)

    settings.recordMLSEnrollment(for: did)
    let recordedWithoutArtifacts = await AccountDeletionCoordinator.resolveChatEnrollmentPreflight(
      forDID: did, experimentalSettings: settings,
      hasLocalMLSArtifactsCheck: { _, _ in false }, remoteDeviceCountLookup: { _ in 0 }
    )
    #expect(recordedWithoutArtifacts == .requiresDeviceApproval)

    let approvedLocal = await AccountDeletionCoordinator.resolveChatEnrollmentPreflight(
      forDID: did, experimentalSettings: settings,
      hasLocalMLSArtifactsCheck: { _, _ in true }, remoteDeviceCountLookup: { _ in 0 }
    )
    #expect(approvedLocal == .approvedOnThisDevice)
  }
}

@Suite("Account deletion preflight execution paths", .serialized)
struct AccountDeletionPreflightExecutionTests {
  @Test("Hosted account deletion fails closed for requiresDeviceApproval and verificationUnavailable")
  @MainActor
  func hostedAccountDeletionFailsClosedForApprovalAndOffline() async throws {
    try await PreflightTestSupport.withHostedDeletionHarness(prefix: "hosted-fail") { harness in
      await #expect(throws: AccountErasureRecoveryRequired.self) {
        try await AccountDeletionCoordinator.performHostedAccountDeletion(
          forDID: harness.did,
          password: "correct-password",
          confirmationToken: "EMAIL-99999",
          pdsURL: PreflightTestSupport.pdsURL,
          storageRoot: harness.root,
          experimentalSettings: harness.settings,
          remoteDeviceCountLookup: { _ in 2 },
          pendingErasureStore: harness.pendingStore,
          localErasureOverride: { _ in harness.recorded.withLock { $0.append("localErasure") } },
          directClient: harness.directClient
        )
      }
      #expect(harness.recorded.withLock { $0 } == ["createSession"])
      #expect(harness.pendingStore.loadAll().isEmpty)

      harness.recorded.withLock { $0.removeAll() }
      await #expect(throws: AccountErasureRecoveryRequired.self) {
        try await AccountDeletionCoordinator.performHostedAccountDeletion(
          forDID: harness.did,
          password: "correct-password",
          confirmationToken: "EMAIL-99999",
          pdsURL: PreflightTestSupport.pdsURL,
          storageRoot: harness.root,
          experimentalSettings: harness.settings,
          remoteDeviceCountLookup: { _ in throw URLError(.notConnectedToInternet) },
          pendingErasureStore: harness.pendingStore,
          localErasureOverride: { _ in harness.recorded.withLock { $0.append("localErasure") } },
          directClient: harness.directClient
        )
      }
      #expect(harness.recorded.withLock { $0 } == ["createSession"])
      #expect(harness.pendingStore.loadAll().isEmpty)
    }
  }

  @Test("Hosted account deletion succeeds for verified notEnrolled accounts")
  @MainActor
  func hostedAccountDeletionSucceedsForNotEnrolled() async throws {
    try await PreflightTestSupport.withHostedDeletionHarness(prefix: "hosted-ok") { harness in
      let outcome = try await AccountDeletionCoordinator.performHostedAccountDeletion(
        forDID: harness.did,
        password: "correct-password",
        confirmationToken: "EMAIL-99999",
        pdsURL: PreflightTestSupport.pdsURL,
        storageRoot: harness.root,
        experimentalSettings: harness.settings,
        remoteDeviceCountLookup: { _ in 0 },
        pendingErasureStore: harness.pendingStore,
        localErasureOverride: { _ in harness.recorded.withLock { $0.append("localErasure") } },
        directClient: harness.directClient
      )
      #expect(outcome == .completed)
      #expect(harness.recorded.withLock { $0 } == ["createSession", "deleteAccount", "localErasure"])
      #expect(harness.pendingStore.loadAll().isEmpty)
    }
  }

  @Test("Hosted account deletion keeps capability minting and redemption for approvedOnThisDevice")
  @MainActor
  func hostedAccountDeletionSucceedsForApprovedDevice() async throws {
    try await PreflightTestSupport.withHostedDeletionHarness(prefix: "hosted-app") { harness in
      let outcome = try await AccountDeletionCoordinator.performHostedAccountDeletion(
        forDID: harness.did,
        password: "correct-password",
        confirmationToken: "EMAIL-99999",
        pdsURL: PreflightTestSupport.pdsURL,
        storageRoot: harness.root,
        chatPreflightState: .approvedOnThisDevice,
        experimentalSettings: harness.settings,
        pendingErasureStore: harness.pendingStore,
        mintRemoteErasureCapability: { did in
          harness.recorded.withLock { $0.append("mintCapability") }
          return LabyrinthErasureCapability(
            accountDid: did,
            capabilityToken: "cap-approved",
            deliveryServiceEndpoint: MLSEnvironment.production.endpointURL,
            deliveryServiceDid: MLSEnvironment.production.bareServiceDID,
            expiresAt: Date().addingTimeInterval(300),
            kind: .deliveryServiceCapability
          )
        },
        remoteMLSErasure: { _ in harness.recorded.withLock { $0.append("remoteMLSErasure") } },
        localErasureOverride: { _ in harness.recorded.withLock { $0.append("localErasure") } },
        directClient: harness.directClient
      )
      #expect(outcome == .completed)
      #expect(
        harness.recorded.withLock { $0 } == [
          "createSession", "mintCapability", "deleteAccount", "remoteMLSErasure", "localErasure"
        ]
      )
    }
  }

  @Test("Catbird data erasure fails closed for requiresDeviceApproval and verificationUnavailable")
  @MainActor
  func catbirdDataErasureFailsClosedForApprovalAndOffline() async throws {
    let targetDID = "did:plc:preflight-erase-fail-\(UUID().uuidString.lowercased())"
    let settings = PreflightTestSupport.makeIsolatedExperimentalSettings()
    let emptyRoot = try PreflightTestSupport.makeTempStorageRoot(prefix: "catbird-erase-fail")
    defer { try? FileManager.default.removeItem(at: emptyRoot) }
    let context = try PreflightTestSupport.makeInMemoryModelContext(seedingDID: targetDID)

    await #expect(throws: AccountErasureRecoveryRequired.self) {
      try await AccountDeletionCoordinator.eraseCatbirdData(
        forDID: targetDID,
        storageRoot: emptyRoot,
        modelContext: context,
        experimentalSettings: settings,
        remoteDeviceCountLookup: { _ in 1 },
        accountRemovalOverride: { _ in }
      )
    }
    #expect(try PreflightTestSupport.settingsCount(forDID: targetDID, in: context) == 1)

    await #expect(throws: AccountErasureRecoveryRequired.self) {
      try await AccountDeletionCoordinator.eraseCatbirdData(
        forDID: targetDID,
        storageRoot: emptyRoot,
        modelContext: context,
        experimentalSettings: settings,
        remoteDeviceCountLookup: { _ in throw URLError(.timedOut) },
        accountRemovalOverride: { _ in }
      )
    }
    #expect(try PreflightTestSupport.settingsCount(forDID: targetDID, in: context) == 1)
  }

  @Test("Catbird data erasure succeeds for verified notEnrolled and approvedOnThisDevice")
  @MainActor
  func catbirdDataErasureSucceedsForNotEnrolledAndApproved() async throws {
    let targetDID = "did:plc:preflight-erase-ok-\(UUID().uuidString.lowercased())"
    let settings = PreflightTestSupport.makeIsolatedExperimentalSettings()
    let emptyRoot = try PreflightTestSupport.makeTempStorageRoot(prefix: "catbird-erase-ok")
    defer { try? FileManager.default.removeItem(at: emptyRoot) }
    let context = try PreflightTestSupport.makeInMemoryModelContext(seedingDID: targetDID)

    var removedDIDs: [String] = []
    try await AccountDeletionCoordinator.eraseCatbirdData(
      forDID: targetDID,
      storageRoot: emptyRoot,
      modelContext: context,
      experimentalSettings: settings,
      remoteDeviceCountLookup: { _ in 0 },
      accountRemovalOverride: { did in removedDIDs.append(did) }
    )
    #expect(removedDIDs == [targetDID])
    #expect(try PreflightTestSupport.settingsCount(forDID: targetDID, in: context) == 0)

    var remoteErased = false
    try await AccountDeletionCoordinator.eraseServerSideLabyrinthDataIfAuthenticated(
      forDID: targetDID,
      storageRoot: emptyRoot,
      chatPreflightState: .approvedOnThisDevice,
      experimentalSettings: settings,
      remoteMLSErasure: { _ in remoteErased = true }
    )
    #expect(remoteErased)
  }
}
