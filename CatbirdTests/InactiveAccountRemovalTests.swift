import CatbirdMLSCore
import Foundation
import Petrel
import Testing

@testable import Catbird

// MARK: - Inactive Account Removal & Preflight Tests

@Suite("Inactive account removal preserves chats by default", .serialized)
struct InactiveAccountRemovalTests {
  private func makeConversation(for accountDID: String) -> CopilotConversation {
    CopilotConversation(
      id: UUID(),
      accountDID: accountDID,
      context: .search(query: "saved history"),
      turns: [CopilotStoredTurn(role: .user, text: "keep this history", createdAt: Date())],
      updatedAt: Date()
    )
  }

  @MainActor
  @Test("AppStateManager.removeAccount defaults to keeping MLS device identity and CopilotHistoryStore")
  func defaultRemoveAccountKeepsChatsAndCopilotHistory() async throws {
    let did = "did:plc:keepinactive\(UUID().uuidString.prefix(8).lowercased())"
    let defaults = UserDefaults(suiteName: MLSAppGroupStorage.appGroupIdentifier) ?? .standard
    let deviceKey = AppState.mlsDeviceIDDefaultsKey(for: did)
    let deviceID = UUID().uuidString.lowercased()
    defaults.set(deviceID, forKey: deviceKey)

    let copilot = CopilotHistoryStore.shared
    try await copilot.save(makeConversation(for: did))
    let copilotURL = await copilot.databaseURL(for: did)

    defer {
      defaults.removeObject(forKey: deviceKey)
      Task { await copilot.clear(accountDID: did) }
    }

    let manager = AppStateManager.isolatedForTesting()
    try await manager.removeAccount(did)

    #expect(AppState.existingMLSDeviceID(for: did, in: defaults) == deviceID)
    #expect(FileManager.default.fileExists(atPath: copilotURL.path))
  }

  @MainActor
  @Test("AppStateManager.removeAccount(erasingChats: true) wipes MLS device identity and CopilotHistoryStore")
  func erasingRemoveAccountWipesChatsAndCopilotHistory() async throws {
    let did = "did:plc:wipeinactive\(UUID().uuidString.prefix(8).lowercased())"
    let defaults = UserDefaults(suiteName: MLSAppGroupStorage.appGroupIdentifier) ?? .standard
    let deviceKey = AppState.mlsDeviceIDDefaultsKey(for: did)
    let deviceID = UUID().uuidString.lowercased()
    defaults.set(deviceID, forKey: deviceKey)

    let copilot = CopilotHistoryStore.shared
    try await copilot.save(makeConversation(for: did))
    let copilotURL = await copilot.databaseURL(for: did)

    defer {
      defaults.removeObject(forKey: deviceKey)
      Task { await copilot.clear(accountDID: did) }
    }

    let manager = AppStateManager.isolatedForTesting()
    try await manager.removeAccount(did, erasingChats: true)

    #expect(defaults.string(forKey: deviceKey) == nil)
    #expect(!FileManager.default.fileExists(atPath: copilotURL.path))
  }

  @MainActor
  @Test("Secondary approval preflight returns nil without minting a device ID when no artifacts or ID exist")
  func secondaryApprovalLookupNeverMintsDeviceID() async throws {
    let did = "did:plc:nomint\(UUID().uuidString.prefix(8).lowercased())"
    let suite = "blue.catbird.tests.inactiveRemoval.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }

    let tempRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent("InactiveApprovalTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempRoot) }

    let context = AppState.SecondaryApprovalLookupContext(
      storageRoot: tempRoot,
      sharedDefaults: defaults
    )
    let state = await AppState.loadSecondaryAccountDeviceApprovalState(
      for: did,
      timeoutSeconds: 1.0,
      context: context
    )

    #expect(state == nil)
    #expect(defaults.string(forKey: AppState.mlsDeviceIDDefaultsKey(for: did)) == nil)
  }

  @Test("Preflight message warns directly when live approval state is unavailable")
  func fallbackWarningWhenApprovalUnavailable() {
    let withArtifacts = SignOutPreflightCoordinator.removeAccountMessage(
      for: nil,
      device: "this iPhone",
      hasLocalMLSArtifacts: true
    )
    #expect(withArtifacts.contains("stay on this iPhone"))
    #expect(withArtifacts.contains("couldn’t check your other devices"))
    #expect(withArtifacts.contains("backup passkey or recovery code"))

    let withoutArtifacts = SignOutPreflightCoordinator.removeAccountMessage(
      for: nil,
      device: "this iPhone",
      hasLocalMLSArtifacts: false
    )
    #expect(withoutArtifacts.contains("stay on this iPhone"))
    #expect(withoutArtifacts.contains("Circle keys"))
    #expect(withoutArtifacts.contains("Ask Catbird history"))
  }

  @Test("Preflight message warns about sole approved device and directs switching for waiting peers")
  func soleDeviceAndWaitingPeersMessages() {
    let peer = DeviceApprovalPeer(
      deviceId: "peer-1",
      displayName: "iPad Pro",
      lastActiveAt: nil
    )
    let waitingMessage = SignOutPreflightCoordinator.removeAccountMessage(
      for: .approved(waiting: [peer], otherApprovedCount: 0),
      device: "this iPhone"
    )
    #expect(waitingMessage.contains("stay on this iPhone"))
    #expect(waitingMessage.contains("iPad Pro"))
    #expect(waitingMessage.contains("Switch to this account to review waiting devices"))
    #expect(waitingMessage.contains("backup passkey or recovery code"))

    let soleMessage = SignOutPreflightCoordinator.removeAccountMessage(
      for: .approved(waiting: [], otherApprovedCount: 0),
      device: "this iPad"
    )
    #expect(soleMessage.contains("stay on this iPad"))
    #expect(soleMessage.contains("only approved device"))
    #expect(soleMessage.contains("backup passkey or recovery code"))
  }

  @Test("Preflight message handles pending, revoked, and multi-device states")
  func pendingRevokedAndApprovedMessages() {
    let pending = SignOutPreflightCoordinator.removeAccountMessage(
      for: .noApprover(holdEndsAt: Date(timeIntervalSince1970: 1_795_000_000)),
      device: "this iPhone"
    )
    #expect(pending.contains("keeps its request waiting"))
    #expect(pending.contains("starts it over"))

    let revoked = SignOutPreflightCoordinator.removeAccountMessage(
      for: .revoked,
      device: "this Mac"
    )
    #expect(revoked.contains("removed from encrypted chat"))
    #expect(!revoked.contains("come back"))

    let approved = SignOutPreflightCoordinator.removeAccountMessage(
      for: .approved(waiting: [], otherApprovedCount: 1),
      device: "this iPhone"
    )
    #expect(approved.contains("stay on this iPhone"))
    #expect(approved.contains("erase its chats"))
  }

  @MainActor
  @Test("Inactive preflight skips secondary lookup when no local MLS artifacts exist and enforces timeout")
  func preflightGatingAndTimeout() async {
    var lookupCalled = false
    let noArtifactDeps = SignOutPreflightCoordinator.InactiveRemovalPreflightDependencies(
      timeoutSeconds: 0.2,
      lookupCachedAppState: { _ in nil },
      hasLocalArtifacts: { _ in false },
      loadSecondaryApprovalState: { _ in
        lookupCalled = true
        return .revoked
      }
    )
    let skipped = await SignOutPreflightCoordinator.resolveInactiveApprovalState(
      for: "did:plc:noartifacts",
      hasLocalArtifacts: false,
      dependencies: noArtifactDeps
    )
    #expect(skipped == nil)
    #expect(!lookupCalled)

    let timedOutDeps = SignOutPreflightCoordinator.InactiveRemovalPreflightDependencies(
      timeoutSeconds: 0.1,
      lookupCachedAppState: { _ in nil },
      hasLocalArtifacts: { _ in true },
      loadSecondaryApprovalState: { _ in
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        return .revoked
      }
    )
    let timedOut = await SignOutPreflightCoordinator.resolveInactiveApprovalState(
      for: "did:plc:slowsecondary",
      hasLocalArtifacts: true,
      dependencies: timedOutDeps
    )
    #expect(timedOut == nil)
  }

  @MainActor
  @Test("Confirming inactive account removal forwards erasingChats false vs true")
  func confirmInactiveRemovalForwardsErasingChatsFlag() async {
    let coordinator = SignOutPreflightCoordinator()
    var recordedCalls: [(String, Bool)] = []

    coordinator.inactiveRemovalTarget = .init(did: "did:plc:acct1", handle: "maya.bsky.social")
    coordinator.isConfirmingInactiveRemoval = true
    await withCheckedContinuation { continuation in
      coordinator.pendingInactiveRemovalCompletion = {
        continuation.resume()
      }
      coordinator.confirmInactiveAccountRemoval(erasingChats: false) { did, erase in
        recordedCalls.append((did, erase))
      }
    }

    coordinator.inactiveRemovalTarget = .init(did: "did:plc:acct2", handle: "studio.bsky.social")
    coordinator.isConfirmingInactiveRemoval = true
    await withCheckedContinuation { continuation in
      coordinator.pendingInactiveRemovalCompletion = {
        continuation.resume()
      }
      coordinator.confirmInactiveAccountRemoval(erasingChats: true) { did, erase in
        recordedCalls.append((did, erase))
      }
    }

    #expect(recordedCalls.count == 2)
    #expect(recordedCalls[0].0 == "did:plc:acct1")
    #expect(recordedCalls[0].1 == false)
    #expect(recordedCalls[1].0 == "did:plc:acct2")
    #expect(recordedCalls[1].1 == true)
  }

  @Test("AppStateManager.removeAccount names both purge scopes based on erasingChats")
  func removeAccountNamesBothPurgeScopes() throws {
    let repositoryRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    let manager = try String(
      contentsOf: repositoryRoot.appendingPathComponent("Catbird/Core/State/AppStateManager.swift"),
      encoding: .utf8
    )
    let signature = "func removeAccount(_ userDID: String, erasingChats: Bool = false) async throws"
    let signatureRange = try #require(manager.range(of: signature), "Missing \(signature)")
    let bodyStart = try #require(manager[signatureRange.upperBound...].firstIndex(of: "{"))
    var depth = 0
    var index = bodyStart
    var body: String?
    while index < manager.endIndex, body == nil {
      switch manager[index] {
      case "{":
        depth += 1
      case "}":
        depth -= 1
        if depth == 0 {
          body = String(manager[bodyStart...index])
        }
      default:
        break
      }
      index = manager.index(after: index)
    }
    let removeBody = try #require(body, "Missing body for \(signature)")
    #expect(removeBody.contains("AccountLocalDataPurger.purge(accountDID:"))
    #expect(removeBody.contains(".allLocalData"))
    #expect(removeBody.contains(".rebuildableCachesOnly"))
  }
}
