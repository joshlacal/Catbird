import Foundation
import Testing
@testable import Catbird
@testable import Petrel

/// Several callbacks can be in flight at once: a link opened twice, or a stale callback arriving
/// while a real one is still exchanging its code. Each one shows sign-in progress while it runs.
/// When they all turn out to be strays, the sign-in has to end up exactly as it was before the
/// first of them, not on the progress another callback showed.
@Suite("Overlapping OAuth callbacks")
@MainActor
struct OverlappingOAuthCallbackTests {
  private typealias GatewayError = ConfidentialGatewayStrategy.GatewayError

  @Test(
    "Overlapping stray gateway callbacks put back the state from before the first one",
    arguments: [
      AuthState.unauthenticated,
      .authenticating(progress: .waitingForCallback)
    ]
  )
  func overlappingStrayGatewayCallbacksRestoreTheBaseline(baseline: AuthState) async throws {
    let gate = CallbackGate()
    let manager = try await Self.makeManager { _, _ in
      await gate.hold()
      throw GatewayError.invalidCallbackURL(.pendingStateMissing)
    }
    manager.updateState(baseline)

    let callbacks = (0..<3).map { _ in
      Task { @MainActor in try await manager.handleGatewayCallback(Self.callback) }
    }
    await gate.waitForArrivals(3)

    // Finishing in the order they started is what used to strand the state: the second callback
    // had taken the first one's progress as the state to put back.
    for callback in callbacks {
      await gate.releaseNext()
      await #expect(throws: Catbird.AuthError.gatewaySignInFailed(.pendingStateMissing)) {
        try await callback.value
      }
    }

    #expect(manager.state == baseline)
  }

  @Test("Overlapping stray OAuth callbacks put back the state from before the first one")
  func overlappingStrayOAuthCallbacksRestoreTheBaseline() async throws {
    let gate = CallbackGate()
    let manager = try await Self.makeManager { _, _ in
      await gate.hold()
      throw Petrel.AuthError.invalidCallbackURL
    }
    let baseline = AuthState.authenticating(progress: .waitingForCallback)
    manager.updateState(baseline)

    let callbacks = (0..<2).map { _ in
      Task { @MainActor in try await manager.handleCallback(Self.callback) }
    }
    await gate.waitForArrivals(2)

    for callback in callbacks {
      await gate.releaseNext()
      await #expect(throws: Catbird.AuthError.invalidCallbackURL) { try await callback.value }
    }

    #expect(manager.state == baseline)
  }

  @Test("A stray callback that finishes after a real failure leaves the error showing")
  func strayAfterRealFailureKeepsTheError() async throws {
    let gate = CallbackGate()
    let calls = CallCounter()
    let manager = try await Self.makeManager { _, _ in
      let call = calls.next()
      await gate.hold()
      if call == 0 { throw GatewayError.exchangeRejected(statusCode: 503) }
      throw GatewayError.invalidCallbackURL(.pendingStateMissing)
    }
    manager.updateState(.authenticating(progress: .waitingForCallback))

    let real = Task { @MainActor in try await manager.handleGatewayCallback(Self.callback) }
    await gate.waitForArrivals(1)
    let stray = Task { @MainActor in try await manager.handleGatewayCallback(Self.callback) }
    await gate.waitForArrivals(2)

    await gate.releaseNext()
    await #expect(throws: Catbird.AuthError.gatewaySignInFailed(.httpStatus(503))) { try await real.value }
    let error = manager.state
    guard case .error = error else {
      Issue.record("Expected the real failure to show an error, got \(error)")
      return
    }

    await gate.releaseNext()
    await #expect(throws: Catbird.AuthError.gatewaySignInFailed(.pendingStateMissing)) {
      try await stray.value
    }

    #expect(manager.state == error)
  }

  // MARK: - Harness

  private static let callback = URL(
    string: "https://catbird.blue/oauth/callback?code=code_1234567890123456789012345678901234567&state=never_started"
  )!

  /// Holds each callback inside its token exchange until the test lets it go, first in first out.
  private actor CallbackGate {
    private var held: [CheckedContinuation<Void, Never>] = []
    private var arrivals = 0
    private var arrivalWaiters: [(count: Int, continuation: CheckedContinuation<Void, Never>)] = []

    func hold() async {
      await withCheckedContinuation { continuation in
        held.append(continuation)
        arrivals += 1
        let ready = arrivalWaiters.filter { $0.count <= arrivals }
        arrivalWaiters.removeAll { $0.count <= arrivals }
        for waiter in ready { waiter.continuation.resume() }
      }
    }

    func waitForArrivals(_ count: Int) async {
      guard arrivals < count else { return }
      await withCheckedContinuation { arrivalWaiters.append((count, $0)) }
    }

    func releaseNext() {
      guard !held.isEmpty else { return }
      held.removeFirst().resume()
    }
  }

  private final class CallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func next() -> Int {
      lock.withLock {
        defer { count += 1 }
        return count
      }
    }
  }

  private static func makeManager(
    handleOAuthCallback: @escaping @Sendable (ATProtoClient, URL) async throws -> Void
  ) async throws -> AuthenticationManager {
    let client = try await ATProtoClient(
      oauthConfig: OAuthConfig(
        clientId: "test-client",
        redirectUri: "https://catbird.blue/oauth/callback",
        scope: "atproto"
      ),
      namespace: "blue.catbird.test.callback.overlap.\(UUID().uuidString)",
      authMode: .gateway(
        try CatbirdGatewayConfiguration.petrelGateway(origin: URL(string: "https://api.catbird.blue")!)
      )
    )
    var overrides = AuthenticationDependencyOverrides()
    overrides.handleOAuthCallback = handleOAuthCallback
    overrides.reportGatewaySignInFailure = { _ in }
    let manager = AuthenticationManager(dependencyOverrides: overrides)
    manager.setClientForTesting(client)
    return manager
  }
}
