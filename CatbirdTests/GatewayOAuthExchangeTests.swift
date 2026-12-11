import Foundation
import Testing
@testable import Petrel
@testable import Catbird

@Suite("Gateway OAuth Direct Continuity Tests")
struct GatewayOAuthExchangeTests {
  private let callbackURL = URL(string: "https://catbird.blue/oauth/callback")!
  private let gatewayURL = URL(string: "https://api.catbird.blue")!

  @Test("GatewayOAuthExchange and legacy fragment callbacks are absent from production wiring")
  func legacyCallbackIngestionRemoved() throws {
    let testsURL = URL(fileURLWithPath: #filePath)
    let repositoryURL = testsURL.deletingLastPathComponent().deletingLastPathComponent()
    let sourcePaths = [
      "Catbird/App/CatbirdApp.swift",
      "Catbird/Core/State/AuthManager.swift",
      "Catbird/Features/Auth/Views/LoginView.swift",
      "Catbird/Features/Auth/Views/AccountSwitcherView.swift",
    ]

    let sources = try sourcePaths.map { relativePath in
      try String(
        contentsOf: repositoryURL.appendingPathComponent(relativePath),
        encoding: .utf8
      )
    }

    #expect(sources.allSatisfy { !$0.contains("GatewayOAuthExchange") })
    #expect(sources.allSatisfy { !$0.contains("gatewayOAuthExchange") })
    #expect(sources.allSatisfy { !$0.contains("GatewayOAuthLegacyCallback") })
    #expect(sources.allSatisfy { !$0.contains("callback#session_id") })
    #expect(sources.allSatisfy { !$0.contains("session_id=") })
    #expect(sources.allSatisfy { !$0.contains("internalCallback.fragment") })
    #expect(sources.allSatisfy { !$0.contains("prepareGatewayLogin") })
    #expect(sources.allSatisfy { !$0.contains("redeemGatewayCallback") })
  }

  @Test("every auth source that finishes a browser sign-in clears flow state on pre-callback exits")
  func authViewPendingAttemptCleanupWiring() throws {
    let testsURL = URL(fileURLWithPath: #filePath)
    let repositoryURL = testsURL.deletingLastPathComponent().deletingLastPathComponent()
    let authURL = repositoryURL.appendingPathComponent("Catbird/Features/Auth")

    // A file that hands a browser callback to the gateway owns that sign-in, so it must also
    // clear the pending attempt when the sign-in ends before the callback arrives.
    var signInOwners: Set<String> = []
    let enumerator = try #require(
      FileManager.default.enumerator(at: authURL, includingPropertiesForKeys: nil)
    )
    for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
      let source = try String(contentsOf: fileURL, encoding: .utf8)
      guard source.contains("handleGatewayCallback(") else { continue }
      signInOwners.insert(fileURL.lastPathComponent)
      #expect(
        source.contains("cancelGatewayOAuthFlow()"),
        "\(fileURL.lastPathComponent) finishes a browser sign-in but never clears a pending attempt"
      )
    }

    // LoginView signs in and adds accounts, including from the account switcher's sheet.
    // AccountReauthentication signs in again to an expired account for the account switcher
    // and the Session Expired alert. The switcher is checked above if it opens its own again.
    #expect(signInOwners.contains("LoginView.swift"))
    #expect(signInOwners.contains("AccountReauthentication.swift"))
  }

  @Test("Shipping gateway login dispatch returns Petrel's bound login URL unchanged without second nonce")
  @MainActor
  func testShippingLoginReturnsPetrelURLUnchanged() async throws {
    let petrelURL = URL(string: "https://api.catbird.blue/auth/login?browser_nonce=test_nonce_32_bytes_unpadded_base64url&redirect_to=https%3A%2F%2Fcatbird.blue%2Foauth%2Fcallback&identifier=alice.test")!

    var capturedOverrides = AuthenticationDependencyOverrides()
    capturedOverrides.startOAuth = { _, _, _, _ in
      return petrelURL
    }

    let authManager = AuthenticationManager(dependencyOverrides: capturedOverrides)
    let dummyClient = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
    authManager.setClientForTesting(dummyClient)

    let dispatchedURL = try await authManager.login(handle: "alice.test")

    #expect(dispatchedURL.absoluteString == petrelURL.absoluteString)
    #expect(dispatchedURL.query?.contains("browser_nonce=test_nonce_32_bytes_unpadded_base64url") == true)
  }

  private final class URLBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _url: URL?
    func set(_ url: URL) {
      lock.lock()
      defer { lock.unlock() }
      _url = url
    }
    func get() -> URL? {
      lock.lock()
      defer { lock.unlock() }
      return _url
    }
  }

  @Test("Shipping gateway callback dispatch passes exact Nest callback directly to handleOAuthCallback")
  @MainActor
  func testShippingGatewayCallbackPassesExactURLDirectly() async throws {
    let nestCallback = URL(string: "https://catbird.blue/oauth/callback?code=nest_code_1234567890")!
    let urlBox = URLBox()

    let namespace = "blue.catbird.test.gateway.\(UUID().uuidString)"
    let storage = KeychainStorage(namespace: namespace)
    let testDID = "did:plc:alice12345"
    let testAccount = Account(
      did: testDID,
      handle: "alice.test",
      pdsURL: URL(string: "https://bsky.social")!
    )
    let testSession = Session(
      accessToken: "access-123",
      refreshToken: "refresh-123",
      createdAt: Date(),
      expiresIn: 7200,
      tokenType: .dpop,
      did: testDID
    )
    try await storage.saveAccount(testAccount, for: testDID)
    try await storage.saveSession(testSession, for: testDID)
    try await storage.saveCurrentDID(testDID)

    let client = try await ATProtoClient(
      oauthConfig: OAuthConfig(
        clientId: "test-client",
        redirectUri: "https://catbird.blue/oauth/callback",
        scope: "atproto"
      ),
      namespace: namespace,
      authMode: .gateway(try CatbirdGatewayConfiguration.petrelGateway(origin: URL(string: "https://api.catbird.blue")!))
    )

    var capturedOverrides = AuthenticationDependencyOverrides()
    capturedOverrides.handleOAuthCallback = { activeClient, url in
      urlBox.set(url)
      // Populate stored account on client
      try await activeClient.switchToAccount(did: testDID)
    }

    let authManager = AuthenticationManager(dependencyOverrides: capturedOverrides)
    authManager.setClientForTesting(client)

    try await authManager.handleGatewayCallback(nestCallback)

    let passedURL = urlBox.get()
    #expect(passedURL?.absoluteString == nestCallback.absoluteString)
    #expect(passedURL?.fragment == nil, "Callback passed to Petrel must never have a fragment")
  }

  @Test("Attacker-deliverable error universal link without matching state does not cancel in-flight login")
  @MainActor
  func testAttackerErrorCallbackDoesNotCancelInFlightLogin() async throws {
    let attackerCallback = URL(string: "https://catbird.blue/oauth/callback?error=access_denied")!
    let namespace = "blue.catbird.test.csrf.\(UUID().uuidString)"

    let client = try await ATProtoClient(
      oauthConfig: OAuthConfig(
        clientId: "test-client",
        redirectUri: "https://catbird.blue/oauth/callback",
        scope: "atproto"
      ),
      namespace: namespace,
      authMode: .gateway(try CatbirdGatewayConfiguration.petrelGateway(origin: URL(string: "https://api.catbird.blue")!))
    )

    var cancelCalled = false
    var capturedOverrides = AuthenticationDependencyOverrides()
    capturedOverrides.startOAuth = { _, _, _, _ in
      return URL(string: "https://api.catbird.blue/auth/login?browser_nonce=123")!
    }
    capturedOverrides.handleOAuthCallback = { _, url in
      // When Petrel rejects unmatched error callback
      throw Catbird.AuthError.invalidCallbackURL
    }

    let authManager = AuthenticationManager(dependencyOverrides: capturedOverrides)
    authManager.setClientForTesting(client)

    // Put AuthManager in authenticating state
    authManager.updateState(.authenticating(progress: .waitingForCallback))

    // Handle attacker callback
    do {
      try await authManager.handleGatewayCallback(attackerCallback)
      Issue.record("Expected handleGatewayCallback to throw invalidCallbackURL")
    } catch let error as Catbird.AuthError {
      #expect(error == Catbird.AuthError.invalidCallbackURL)
    }

    // State MUST NOT have been transitioned to error, flow is NOT cancelled
    if case .authenticating = authManager.state {
      // In-flight authentication state preserved
    } else {
      Issue.record("Expected AuthManager state to remain .authenticating, got \(authManager.state)")
    }
  }

  @Test("Error callback with mismatched state does not cancel in-flight flow")
  @MainActor
  func testMismatchedStateErrorCallbackPreservesFlowState() async throws {
    let mismatchedCallback = URL(string: "https://catbird.blue/oauth/callback?error=access_denied&state=attacker_state_token")!
    let namespace = "blue.catbird.test.csrf.mismatch.\(UUID().uuidString)"

    let client = try await ATProtoClient(
      oauthConfig: OAuthConfig(
        clientId: "test-client",
        redirectUri: "https://catbird.blue/oauth/callback",
        scope: "atproto"
      ),
      namespace: namespace,
      authMode: .gateway(try CatbirdGatewayConfiguration.petrelGateway(origin: URL(string: "https://api.catbird.blue")!))
    )

    var capturedOverrides = AuthenticationDependencyOverrides()
    capturedOverrides.handleOAuthCallback = { _, _ in
      throw Catbird.AuthError.invalidCallbackURL
    }

    let authManager = AuthenticationManager(dependencyOverrides: capturedOverrides)
    authManager.setClientForTesting(client)
    authManager.updateState(.authenticating(progress: .waitingForCallback))

    do {
      try await authManager.handleGatewayCallback(mismatchedCallback)
      Issue.record("Expected handleGatewayCallback to throw invalidCallbackURL")
    } catch let error as Catbird.AuthError {
      #expect(error == Catbird.AuthError.invalidCallbackURL)
    }

    // Auth state must remain .authenticating
    if case .authenticating = authManager.state {
      // Success
    } else {
      Issue.record("Expected AuthManager state to remain .authenticating, got \(authManager.state)")
    }
  }

  private final class CounterBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _count = 0
    func increment() {
      lock.lock()
      defer { lock.unlock() }
      _count += 1
    }
    var count: Int {
      lock.lock()
      defer { lock.unlock() }
      return _count
    }
  }

  @MainActor
  private final class PermissionUpgradeLatch {
    private var started = false
    private var startedContinuation: CheckedContinuation<Void, Never>?
    private var resumeContinuation: CheckedContinuation<URL, Error>?

    func suspendPresentation() async throws -> URL {
      started = true
      startedContinuation?.resume()
      startedContinuation = nil
      return try await withCheckedThrowingContinuation { continuation in
        resumeContinuation = continuation
      }
    }

    func waitUntilStarted() async {
      if started { return }
      await withCheckedContinuation { continuation in
        startedContinuation = continuation
      }
    }

    func resume(with url: URL) {
      resumeContinuation?.resume(returning: url)
      resumeContinuation = nil
    }
  }

  @MainActor
  private final class StateRecorder {
    private(set) var states: [AuthState] = []
    func record(_ state: AuthState) {
      states.append(state)
    }
  }

  @Test("Unsolicited gateway and legacy callbacks while signed in preserve state and in-flight permission upgrade")
  @MainActor
  func unsolicitedCallbacksWhileAuthenticatedPreserveSessionAndPermissionUpgrade() async throws {
    let testDID = "did:plc:signedinowner123"
    let namespace = "blue.catbird.test.unsolicited.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: namespace))
    defer {
      defaults.removePersistentDomain(forName: namespace)
      _ = KeychainManager.nukeAllKeychainItems(forNamespace: namespace)
    }
    let client = try await ATProtoClient(
      oauthConfig: OAuthConfig(
        clientId: "test-client",
        redirectUri: "https://catbird.blue/oauth/callback",
        scope: "atproto"
      ),
      namespace: namespace,
      authMode: .gateway(try CatbirdGatewayConfiguration.petrelGateway(origin: gatewayURL))
    )

    let callbackCalls = CounterBox()
    var overrides = AuthenticationDependencyOverrides()
    overrides.handleOAuthCallback = { _, _ in
      callbackCalls.increment()
    }

    let authManager = AuthenticationManager(
      userDefaults: defaults,
      dependencyOverrides: overrides,
      configureBiometrics: false
    )
    authManager.setAuthenticatedForTesting(did: testDID, client: client)

    authManager.fetchGrantedScopesHook = { _ in ["atproto"] }
    authManager.startGatewayScopeUpgradeHook = { _, _, _ in
      URL(string: "https://api.catbird.blue/auth/upgrade")!
    }
    authManager.completeGatewayScopeUpgradeHook = { _, expectedDID in
      #expect(expectedDID == testDID)
      return ["atproto", GatewayPermission.circleSpaces.rawValue]
    }

    let stateRecorder = StateRecorder()
    let stateStream = authManager.stateChanges
    let observerTask = Task { @MainActor in
      for await observed in stateStream {
        stateRecorder.record(observed)
      }
    }
    defer { observerTask.cancel() }

    let latch = PermissionUpgradeLatch()
    let upgradeTask = Task { @MainActor in
      try await authManager.ensureGatewayPermission(.circleSpaces) { _ in
        try await latch.suspendPresentation()
      }
    }

    await latch.waitUntilStarted()

    let unsolicitedGateway = URL(string: "https://catbird.blue/oauth/callback?code=attacker_code")!
    let unsolicitedLegacy = URL(string: "blue.catbird://oauth/callback?code=attacker_code")!

    await #expect(throws: Catbird.AuthError.invalidCallbackURL) {
      try await authManager.handleGatewayCallback(unsolicitedGateway)
    }
    #expect(authManager.state == .authenticated(userDID: testDID))

    await #expect(throws: Catbird.AuthError.invalidCallbackURL) {
      try await authManager.handleCallback(unsolicitedLegacy)
    }
    #expect(authManager.state == .authenticated(userDID: testDID))
    #expect(callbackCalls.count == 0)

    latch.resume(with: GatewayPermission.permissionCallbackURL)
    try await upgradeTask.value
    await Task.yield()
    #expect(authManager.state == .authenticated(userDID: testDID))
    #expect(stateRecorder.states.isEmpty)
  }

  @Test("Invalid callbacks during an active OAuth flow restore the exact prior authenticating state")
  @MainActor
  func invalidCallbackDuringActiveFlowRestoresExactPriorState() async throws {
    let namespace = "blue.catbird.test.restore.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: namespace))
    defer {
      defaults.removePersistentDomain(forName: namespace)
      _ = KeychainManager.nukeAllKeychainItems(forNamespace: namespace)
    }
    let client = try await ATProtoClient(
      oauthConfig: OAuthConfig(
        clientId: "test-client",
        redirectUri: "https://catbird.blue/oauth/callback",
        scope: "atproto"
      ),
      namespace: namespace,
      authMode: .gateway(try CatbirdGatewayConfiguration.petrelGateway(origin: gatewayURL))
    )

    var overrides = AuthenticationDependencyOverrides()
    overrides.startOAuth = { _, _, _, _ in
      URL(string: "https://api.catbird.blue/auth/login?browser_nonce=restore_test")!
    }
    overrides.handleOAuthCallback = { _, _ in
      throw Catbird.AuthError.invalidCallbackURL
    }

    let authManager = AuthenticationManager(
      userDefaults: defaults,
      dependencyOverrides: overrides,
      configureBiometrics: false
    )
    authManager.setClientForTesting(client)

    _ = try await authManager.login(handle: "alice.test")
    #expect(authManager.hasActiveOAuthFlowForTesting == true)
    authManager.updateState(.authenticating(progress: .waitingForCallback))

    let badGateway = URL(string: "https://catbird.blue/oauth/callback?code=bad")!
    await #expect(throws: Catbird.AuthError.invalidCallbackURL) {
      try await authManager.handleGatewayCallback(badGateway)
    }
    #expect(authManager.state == .authenticating(progress: .waitingForCallback))
    #expect(authManager.hasActiveOAuthFlowForTesting == true)

    let badLegacy = URL(string: "blue.catbird://oauth/callback?code=bad")!
    await #expect(throws: Catbird.AuthError.invalidCallbackURL) {
      try await authManager.handleCallback(badLegacy)
    }
    #expect(authManager.state == .authenticating(progress: .waitingForCallback))
    #expect(authManager.hasActiveOAuthFlowForTesting == true)
  }

  @Test("Sign-up, add-account, login, and expired-account reauth track active flow and clear on completion or exit")
  @MainActor
  func oauthInitiatorsTrackAndClearActiveFlowMarker() async throws {
    let testDID = "did:plc:flowlifecycle123"
    let namespace = "blue.catbird.test.lifecycle.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: namespace))
    defer {
      defaults.removePersistentDomain(forName: namespace)
      _ = KeychainManager.nukeAllKeychainItems(forNamespace: namespace)
    }
    let storage = KeychainStorage(namespace: namespace)
    try await storage.saveAccount(
      Account(did: testDID, handle: "alice.test", pdsURL: URL(string: "https://bsky.social")!),
      for: testDID
    )
    try await storage.saveSession(
      Session(
        accessToken: "access-123",
        refreshToken: "refresh-123",
        createdAt: Date(),
        expiresIn: 7200,
        tokenType: .dpop,
        did: testDID
      ),
      for: testDID
    )
    try await storage.saveCurrentDID(testDID)

    let client = try await ATProtoClient(
      oauthConfig: OAuthConfig(
        clientId: "test-client",
        redirectUri: "https://catbird.blue/oauth/callback",
        scope: "atproto"
      ),
      namespace: namespace,
      authMode: .gateway(try CatbirdGatewayConfiguration.petrelGateway(origin: gatewayURL))
    )

    var overrides = AuthenticationDependencyOverrides()
    overrides.startOAuth = { _, _, _, _ in
      URL(string: "https://api.catbird.blue/auth/login?browser_nonce=lifecycle")!
    }
    overrides.startSignUp = { _, _ in
      URL(string: "https://api.catbird.blue/auth/signup?browser_nonce=lifecycle")!
    }
    overrides.handleOAuthCallback = { activeClient, _ in
      try await activeClient.switchToAccount(did: testDID)
    }
    overrides.logoutAccount = { _, _ in }
    overrides.logoutCurrentAccount = { _ in }

    let authManager = AuthenticationManager(
      userDefaults: defaults,
      dependencyOverrides: overrides,
      configureBiometrics: false
    )
    authManager.setAuthenticatedForTesting(did: testDID, client: client)
    #expect(authManager.hasActiveOAuthFlowForTesting == false)

    // 1. startSignUp marks active flow while signed in, allows callback, and clears marker on completion
    _ = try await authManager.startSignUp(pdsURL: URL(string: "https://bsky.social")!)
    #expect(authManager.hasActiveOAuthFlowForTesting == true)
    try await authManager.handleGatewayCallback(URL(string: "https://catbird.blue/oauth/callback?code=signup_ok")!)
    #expect(authManager.hasActiveOAuthFlowForTesting == false)
    #expect(authManager.state == .authenticated(userDID: testDID))

    // 2. addAccount marks active flow and cancelGatewayOAuthFlow clears it
    _ = try await authManager.addAccount(handle: "bob.test")
    #expect(authManager.hasActiveOAuthFlowForTesting == true)
    await authManager.cancelGatewayOAuthFlow()
    #expect(authManager.hasActiveOAuthFlowForTesting == false)

    // 3. login marks active flow and resetError clears it
    _ = try await authManager.login(handle: "alice.test")
    #expect(authManager.hasActiveOAuthFlowForTesting == true)
    authManager.resetError()
    #expect(authManager.hasActiveOAuthFlowForTesting == false)

    // 4. startOAuthFlowForExpiredAccount marks active flow and logout clears it
    authManager.storeHandle("alice.test", for: testDID)
    authManager.setAuthenticatedForTesting(did: testDID, client: client)
    await authManager.handleGatewaySessionFailure(did: testDID, reason: "expired") { _ in true }
    authManager.setClientForTesting(client)
    let reauthURL = try await authManager.startOAuthFlowForExpiredAccount()
    #expect(reauthURL != nil)
    #expect(authManager.hasActiveOAuthFlowForTesting == true)
    await authManager.logout(isManual: true)
    #expect(authManager.hasActiveOAuthFlowForTesting == false)
  }
}
