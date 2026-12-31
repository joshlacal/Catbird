import CatbirdMLSCore
import Foundation
import Petrel
import Testing

@testable import Catbird

/// Workspaces need permissions that a chat-only sign-in does not have. These pin the exact
/// strings, and that Catbird asks for them only when someone taps a workspace action.
@Suite("Workspace permissions", .serialized)
struct WorkspacePermissionsTests {
  private typealias Fixtures = WorkspacesPhase1TestSupport
  private static let did = "did:plc:test1234"
  private static let upgradeURL = URL(string: "https://nest.catbird.blue/auth/upgrade?session=123")!
  private static let callback = URL(string: "https://catbird.blue/oauth/permission-callback?code=one-time")!

  /// Must equal the entries in the published client metadata and in Nest's upgrade allowlist.
  private static let workspaceScopes: Set<String> = [
    "include:org.atgrp.authParticipate",
    "space:blue.catbird.chat.workspace?action=read&authority=*&skey=self",
    "space:blue.catbird.chat.channels?action=read&authority=*",
    "space:blue.catbird.partridge.mailbox?action=create&action=delete&action=read&action=update&collection=blue.catbird.partridge.attachmentManifest&collection=blue.catbird.partridge.channelKeyring&collection=blue.catbird.partridge.circleOwnerState&collection=blue.catbird.partridge.device&collection=blue.catbird.partridge.epoch&collection=blue.catbird.partridge.epochMember&collection=blue.catbird.partridge.inviteLinkSecret&collection=blue.catbird.partridge.otcSession&collection=blue.catbird.partridge.ownerBatch&collection=blue.catbird.partridge.readState&collection=blue.catbird.partridge.virtualDevice&manage=create&manage=delete",
    "space:blue.catbird.partridge.conversation?action=create&action=delete&action=read&action=update&authority=*&collection=blue.catbird.partridge.attachmentManifest&collection=blue.catbird.partridge.authorRedaction&collection=blue.catbird.partridge.batch&collection=blue.catbird.partridge.eraLink&collection=blue.catbird.partridge.mek"
  ]

  @MainActor
  private func makeTestAuthManager() async throws -> AuthenticationManager {
    let suiteName = "test-workspace-auth-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suiteName))
    let manager = AuthenticationManager(userDefaults: defaults)
    let client = try await ATProtoClient(
      baseURL: URL(string: "https://bsky.social")!,
      oauthConfig: CatbirdOAuthScopes.makeConfiguration(profile: .granular),
      namespace: "blue.catbird.test.workspaces",
      authMode: .legacy,
      userAgent: "CatbirdTest/1.0"
    )
    manager.setAuthenticatedForTesting(did: Self.did, client: client)
    return manager
  }

  // MARK: - Scope Set

  @Test("The scope strings match the client metadata and leave the chat set alone")
  func scopeStringsAreExact() {
    #expect(WorkspacePermissions.required == EncryptedSpacePermissions.chat.union(Self.workspaceScopes))
    #expect(EncryptedSpacePermissions.chat.isDisjoint(with: Self.workspaceScopes))
    // Nest refuses an upgrade that names more than 16 scopes.
    #expect(WorkspacePermissions.required.count <= 16)
  }

  @Test("A chat grant is missing only the workspace scopes")
  func chatGrantIsNotEnough() {
    let missing = WorkspacePermissions.missing(in: EncryptedSpacePermissions.chat, for: Self.did)
    #expect(missing == Self.workspaceScopes)
    #expect(WorkspacePermissions.missing(in: WorkspacePermissions.required, for: Self.did).isEmpty)
  }

  @Test("A server may report the groups permission set as its parts, but only complete ones count")
  func expandedPermissionSetCounts() {
    let methods = WorkspacePermissions.participateMethods.map { "lxm=\($0)" }.joined(separator: "&")
    let base = WorkspacePermissions.required.subtracting([WorkspacePermissions.participateScope])
    let spaces: Set<String> = [
      "space:org.atgrp.meta?skey=self&authority=*&action=read",
      "space:org.atgrp.members?action=create&action=delete&action=read&action=update&authority=*&collection=org.atgrp.confirmation&skey=self",
      "space:org.atgrp.inbox?action=read&authority=\(Self.did)&manage=create&skey=self"
    ]
    let expanded = base.union(spaces).union(["rpc?aud=*&\(methods)"])
    #expect(WorkspacePermissions.missing(in: expanded, for: Self.did).isEmpty)

    let separate = base.union(spaces).union(WorkspacePermissions.participateMethods.map { "rpc:\($0)?aud=*" })
    #expect(WorkspacePermissions.missing(in: separate, for: Self.did).isEmpty)

    let oneMethod = base.union(spaces).union(["rpc:org.atgrp.requestJoin?aud=*"])
    #expect(
      WorkspacePermissions.missing(in: oneMethod, for: Self.did) == [WorkspacePermissions.participateScope])

    let oneAudience = base.union(spaces).union(["rpc?aud=did:web:groups.example.org&\(methods)"])
    #expect(
      WorkspacePermissions.missing(in: oneAudience, for: Self.did) == [WorkspacePermissions.participateScope])

    let noSpaces = base.union(["rpc?aud=*&\(methods)"])
    #expect(
      WorkspacePermissions.missing(in: noSpaces, for: Self.did) == [WorkspacePermissions.participateScope])
  }

  // MARK: - Consent

  @Test("One consent asks for the missing scopes, and a second tap opens nothing")
  @MainActor
  func asksOnceForMissingScopes() async throws {
    let manager = try await makeTestAuthManager()
    var grant = EncryptedSpacePermissions.chat.union(["atproto"])
    var requests: [Set<String>] = []
    manager.fetchGrantedScopesHook = { _ in grant }
    manager.startGatewayScopeUpgradeHook = { requested, _, _ in
      requests.append(requested)
      return Self.upgradeURL
    }
    manager.completeGatewayScopeUpgradeHook = { _, _ in
      grant.formUnion(Self.workspaceScopes)
      return grant
    }
    var presentations = 0
    for _ in 0..<2 {
      try await manager.ensureWorkspacePermissions { _ in
        presentations += 1
        return Self.callback
      }
    }
    #expect(requests == [Self.workspaceScopes])
    #expect(presentations == 1)
  }

  @Test("A partial grant does not count as access")
  @MainActor
  func partialGrantIsRefused() async throws {
    let manager = try await makeTestAuthManager()
    let partial = EncryptedSpacePermissions.chat.union(["atproto", WorkspacePermissions.workspaceReadScope])
    manager.fetchGrantedScopesHook = { _ in partial }
    manager.startGatewayScopeUpgradeHook = { _, _, _ in Self.upgradeURL }
    manager.completeGatewayScopeUpgradeHook = { _, _ in partial }
    await #expect(throws: GatewayPermissionError.permissionDenied) {
      try await manager.ensureWorkspacePermissions { _ in Self.callback }
    }
  }

  // MARK: - Store

  @MainActor
  private func makeAppState() async -> AppState {
    let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    return AppState(userDID: Fixtures.personalDID, client: client)
  }

  @MainActor
  private func makeStore(_ operations: WorkspaceOperations) -> WorkspaceStore {
    WorkspaceStore(operations: operations, settings: Fixtures.makeIsolatedSettings())
  }

  @Test("Opening the sheet without permission makes no workspace request and shows no error")
  @MainActor
  func refreshWaitsForPermission() async throws {
    var calls = 0
    var allowed = false
    var operations = Fixtures.makeTrackingOperations(
      onNetworkCall: { calls += 1 },
      discoveryResult: WorkspaceDiscoveryResult(workspaces: [Fixtures.makeSampleWorkspace()], withoutChannels: [])
    )
    operations.hasPermissions = { _ in allowed }
    operations.ensurePermissions = { _, _ in
      Issue.record("Loading must not open the permission page")
    }
    let store = makeStore(operations)
    let appState = await makeAppState()

    #expect(await store.refreshIfPermitted(appState: appState, forceUserInitiated: true) == false)
    #expect(store.needsPermissions)
    #expect(store.statusBannerError == nil)
    #expect(calls == 0)

    allowed = true
    #expect(await store.refreshIfPermitted(appState: appState, forceUserInitiated: true))
    #expect(!store.needsPermissions)
    #expect(calls >= 1)
  }

  @Test("Allowing continues, closing the page stays quiet, and a refusal says why")
  @MainActor
  func permissionRequestOutcomes() async throws {
    var result: Result<Void, GatewayPermissionError> = .success(())
    var operations = Fixtures.makeTrackingOperations(
      onNetworkCall: {},
      discoveryResult: WorkspaceDiscoveryResult(workspaces: [], withoutChannels: [])
    )
    operations.ensurePermissions = { _, _ in try result.get() }
    let store = makeStore(operations)
    let appState = await makeAppState()
    let present: @MainActor (URL) async throws -> URL = { _ in Self.callback }

    store.needsPermissions = true
    #expect(await store.requestPermissions(appState: appState, present: present))
    #expect(!store.needsPermissions)

    store.needsPermissions = true
    result = .failure(.cancelled)
    #expect(await store.requestPermissions(appState: appState, present: present) == false)
    #expect(store.needsPermissions)
    #expect(store.statusBannerError == nil)

    result = .failure(.permissionDenied)
    #expect(await store.requestPermissions(appState: appState, present: present) == false)
    #expect(store.statusBannerError == GatewayPermissionError.permissionDenied.errorDescription)
    #expect(!store.isSubmitting)
  }
}
