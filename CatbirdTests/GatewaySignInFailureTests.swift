import Foundation
import os
import Testing
@testable import Catbird
@testable import Petrel
#if canImport(Sentry)
import Sentry
#endif

/// A failed gateway sign-in has to say which step failed: in the alert, in the local log and in
/// the one diagnostic it sends. These tests pin the class, the sentence and what leaves the device.
@Suite("Gateway sign-in failure classification")
struct GatewaySignInFailureTests {
  private typealias GatewayError = ConfidentialGatewayStrategy.GatewayError
  private typealias Name = GatewaySignInFailureClass.Name

  private static let genericMessage = "Sign-in didn’t finish. Try again."

  // MARK: - Class

  @Test("Each named failure reports its own class, with a code only where one exists", arguments: [
    (GatewaySignInFailure.preflightAddressRefused, "preflight_address_refused", Int?.none),
    (.connectionAddressRefused, "connection_address_refused", nil),
    (.hostLookupFailed, "host_lookup_failed", nil),
    (.transport(urlErrorCode: NSURLErrorCannotFindHost), "transport_error", NSURLErrorCannotFindHost),
    (.transport(urlErrorCode: nil), "transport_error", nil),
    (.httpStatus(401), "http_status", 401),
    (.httpStatus(503), "http_status", 503),
    (.pendingStateMissing, "pending_state_missing", nil),
    (.pendingStateExpired, "pending_state_expired", nil),
    (.pendingStateUnreadable, "pending_state_unreadable", nil),
    (.callbackMalformed, "callback_malformed", nil),
    (.callbackRejected, "callback_rejected", nil),
    (.sessionUnusable, "session_unusable", nil)
  ])
  func classForNamedFailure(failure: GatewaySignInFailure, name: String, code: Int?) {
    let failureClass = GatewaySignInFailureClass(failure)
    #expect(failureClass.name.rawValue == name)
    #expect(failureClass.code == code)
    #expect(GatewaySignInFailureClass(Catbird.AuthError.gatewaySignInFailed(failure)) == failureClass)
  }

  @Test("Failures outside Petrel's gateway errors still get a class, and a cancellation gets none")
  func classForOtherErrors() {
    #expect(GatewaySignInFailureClass(Catbird.AuthError.cancelled) == nil)
    #expect(GatewaySignInFailureClass(Catbird.AuthError.timeout)?.name == .timeout)
    #expect(GatewaySignInFailureClass(Catbird.AuthError.clientNotInitialized)?.name == .clientUnavailable)
    #expect(GatewaySignInFailureClass(Catbird.AuthError.invalidUserDID)?.name == .accountUnconfirmed)
    #expect(GatewaySignInFailureClass(Catbird.AuthError.invalidCredentials)?.name == .credentialsRejected)
    #expect(GatewaySignInFailureClass(Catbird.AuthError.invalidCallbackURL)?.name == .callbackMalformed)
    #expect(GatewaySignInFailureClass(Catbird.AuthError.badResponse(502)) == .init(name: .httpStatus, code: 502))
    #expect(
      GatewaySignInFailureClass(Catbird.AuthError.unknown(URLError(.timedOut)))
        == .init(name: .transportError, code: NSURLErrorTimedOut)
    )
    #expect(
      GatewaySignInFailureClass(Catbird.AuthError.unknown(Petrel.NetworkError.securityViolation))?.name
        == .preflightAddressRefused
    )
    struct Opaque: Error {}
    #expect(GatewaySignInFailureClass(Catbird.AuthError.unknown(Opaque()))?.name == .unclassified)
  }

  // MARK: - What Petrel throws

  @Test("Petrel's gateway errors are matched by type and keep the step that failed")
  func gatewayErrorsAreMatchedByType() {
    func failure(_ error: Error) -> Catbird.AuthError {
      AuthenticationManager.callbackFailure(from: error, isGatewayCallback: true)
    }
    #expect(failure(Petrel.NetworkError.securityViolation) == .gatewaySignInFailed(.preflightAddressRefused))
    #expect(
      failure(GatewayError.networkError(Petrel.NetworkError.securityViolation))
        == .gatewaySignInFailed(.connectionAddressRefused)
    )
    #expect(
      failure(GatewayError.networkError(URLError(.cannotFindHost)))
        == .gatewaySignInFailed(.transport(urlErrorCode: NSURLErrorCannotFindHost))
    )
    #expect(failure(GatewayError.sessionExpired) == .gatewaySignInFailed(.httpStatus(401)))
    #expect(failure(GatewayError.exchangeRejected(statusCode: 503)) == .gatewaySignInFailed(.httpStatus(503)))
    #expect(failure(GatewayError.invalidSession) == .gatewaySignInFailed(.sessionUnusable))
    #expect(failure(GatewayError.invalidCallbackURL(.pendingStateMissing)) == .gatewaySignInFailed(.pendingStateMissing))
    #expect(failure(GatewayError.invalidCallbackURL(.pendingStateExpired)) == .gatewaySignInFailed(.pendingStateExpired))

    #expect(failure(CancellationError()) == .cancelled)
    #expect(failure(Petrel.AuthError.cancelled) == .cancelled)
    #expect(failure(Petrel.AuthError.timeout) == .timeout)
    #expect(failure(Catbird.AuthError.invalidCallbackURL) == .invalidCallbackURL)
  }

  @Test("A callback that never matched a sign-in leaves the sign-in in flight alone")
  func strayCallbacksLeaveTheFlowAlone() {
    let stray: [GatewaySignInFailure] = [
      .callbackMalformed, .callbackRejected, .pendingStateMissing, .pendingStateExpired, .pendingStateUnreadable
    ]
    let real: [GatewaySignInFailure] = [
      .preflightAddressRefused, .connectionAddressRefused, .hostLookupFailed,
      .transport(urlErrorCode: nil), .httpStatus(401), .sessionUnusable
    ]
    #expect(stray.allSatisfy { Catbird.AuthError.gatewaySignInFailed($0).leavesInFlightSignInAlone })
    #expect(real.allSatisfy { !Catbird.AuthError.gatewaySignInFailed($0).leavesInFlightSignInAlone })
    #expect(Catbird.AuthError.invalidCallbackURL.leavesInFlightSignInAlone)

    // On the direct OAuth path a gateway refusal is still only a stray callback.
    let direct = AuthenticationManager.callbackFailure(
      from: GatewayError.invalidCallbackURL(.pendingStateMissing), isGatewayCallback: false
    )
    #expect(direct == .invalidCallbackURL)
  }

  // MARK: - Message

  @Test("The address safety check tells the person a VPN, proxy or content blocker may be in the way")
  func addressRefusalMessage() {
    for failure in [GatewaySignInFailure.preflightAddressRefused, .connectionAddressRefused] {
      let message = AuthenticationManager.userFacingMessage(for: Catbird.AuthError.gatewaySignInFailed(failure))
      #expect(message.contains("VPN"))
      #expect(message.contains("proxy"))
      #expect(message.contains("content blocker"))
      #expect(message.contains("Turn it off and try again."))
    }
  }

  @Test("Each kind of failure reads differently, and none falls back to the generic sentence")
  func messagesAreDistinct() {
    let failures: [GatewaySignInFailure] = [
      .preflightAddressRefused,
      .transport(urlErrorCode: NSURLErrorNotConnectedToInternet),
      .transport(urlErrorCode: NSURLErrorCannotFindHost),
      .transport(urlErrorCode: NSURLErrorSecureConnectionFailed),
      .transport(urlErrorCode: NSURLErrorTimedOut),
      .transport(urlErrorCode: NSURLErrorCannotConnectToHost),
      .httpStatus(401),
      .httpStatus(429),
      .httpStatus(503),
      .httpStatus(400),
      .pendingStateMissing,
      .pendingStateExpired,
      .sessionUnusable
    ]
    let messages = failures.map { AuthenticationManager.userFacingMessage(for: Catbird.AuthError.gatewaySignInFailed($0)) }
    #expect(Set(messages).count == failures.count)
    #expect(!messages.contains(Self.genericMessage))
    #expect(messages.allSatisfy { !$0.contains("-10") && !$0.contains("401") && !$0.contains("503") })
  }

  @Test("Failures with the same cause and remedy share a sentence")
  func messagesGroupByRemedy() {
    func message(_ failure: GatewaySignInFailure) -> String { failure.userFacingMessage }
    #expect(message(.hostLookupFailed) == message(.transport(urlErrorCode: NSURLErrorDNSLookupFailed)))
    #expect(message(.transport(urlErrorCode: NSURLErrorNetworkConnectionLost)) == message(.transport(urlErrorCode: NSURLErrorNotConnectedToInternet)))
    #expect(message(.transport(urlErrorCode: NSURLErrorServerCertificateUntrusted)) == message(.transport(urlErrorCode: NSURLErrorSecureConnectionFailed)))
    #expect(message(.transport(urlErrorCode: nil)) == message(.transport(urlErrorCode: NSURLErrorCannotConnectToHost)))
    #expect(message(.httpStatus(500)) == message(.httpStatus(503)))
    #expect(message(.pendingStateUnreadable) == message(.pendingStateMissing))
    #expect(message(.pendingStateMissing).hasSuffix("Start again."))
    #expect(message(.pendingStateExpired).hasSuffix("Start again."))
    #expect(message(.callbackMalformed) == Self.genericMessage)
  }

  @Test("Gateway errors read through their wrapper everywhere the app classifies an error")
  func generalClassificationUnwrapsGatewayErrors() {
    #expect(UserFacingError.kind(of: GatewayError.networkError(URLError(.notConnectedToInternet))) == .offline)
    #expect(UserFacingError.kind(of: GatewayError.networkError(URLError(.timedOut))) == .timedOut)
    #expect(UserFacingError.kind(of: GatewayError.temporarilyUnavailable(statusCode: 503)) == .server)
    #expect(UserFacingError.kind(of: GatewayError.temporarilyUnavailable(statusCode: 429)) == .rateLimited)
    #expect(UserFacingError.kind(of: GatewayError.sessionExpired) == .signInRequired)
    #expect(UserFacingError.kind(of: Petrel.NetworkError.securityViolation) == .other)
  }

  // MARK: - What leaves the device

  @Test("The report carries the class and code as tags and nothing else")
  func tagsCarryOnlyClassAndCode() {
    #expect(GatewaySignInFailureClass(name: .preflightAddressRefused).tags == ["gateway_signin.failure": "preflight_address_refused"])
    #expect(
      GatewaySignInFailureClass(name: .transportError, code: NSURLErrorCannotFindHost).tags
        == ["gateway_signin.failure": "transport_error", "gateway_signin.code": "-1003"]
    )
    #expect(GatewaySignInFailureClass(name: .httpStatus, code: 503).logLine == "http_status code=503")
    // Sentry drops tag keys longer than 32 characters.
    #expect(GatewaySignInFailureClass.classTag.count <= 32)
    #expect(GatewaySignInFailureClass.codeTag.count <= 32)
  }

  @Test("Only values the class type can produce are reportable")
  func reportableValuesAreAClosedSet() {
    for name in Name.allCases {
      #expect(GatewaySignInFailureClass.isReportable(tag: GatewaySignInFailureClass.classTag, value: name.rawValue))
    }
    for code in ["-1003", "-1200", "401", "503", "0"] {
      #expect(GatewaySignInFailureClass.isReportable(tag: GatewaySignInFailureClass.codeTag, value: code))
    }
    let refused = [
      "did:plc:ewvi7nxzyoun6zhxrhs64oiz", "alice.bsky.social", "https://catbird.blue/oauth/callback?code=abc",
      "transport_error ", "TRANSPORT_ERROR", "", "12345", "-10000", "1e3", "+401", "0401", " 401"
    ]
    for value in refused {
      #expect(!GatewaySignInFailureClass.isReportable(tag: GatewaySignInFailureClass.classTag, value: value))
      #expect(!GatewaySignInFailureClass.isReportable(tag: GatewaySignInFailureClass.codeTag, value: value))
    }
    #expect(!GatewaySignInFailureClass.isReportable(tag: "category", value: "transport_error"))
  }

  #if canImport(Sentry)
  @Test("The telemetry sanitizer keeps the class and code and still strips everything else")
  @MainActor  // Sentry reads UIApplication state when it builds an event.
  func sanitizerKeepsTheClass() {
    for name in Name.allCases {
      let event = Event(level: .error)
      event.message = SentryMessage(formatted: "Gateway sign-in callback failed for did:plc:ewvi7nxzyoun6zhxrhs64oiz")
      event.tags = GatewaySignInFailureClass(name: name, code: -1003).tags.merging([
        "category": "Petrel.Authentication",
        "handle": "alice.bsky.social"
      ]) { current, _ in current }
      event.extra = ["url": "https://catbird.blue/oauth/callback?code=abc"]

      let sanitized = GlitchTipEventSanitizer.sanitize(event)

      #expect(sanitized.tags == [
        "category": "Petrel.Authentication",
        "gateway_signin.failure": name.rawValue,
        "gateway_signin.code": "-1003"
      ])
      #expect(sanitized.message?.formatted == "Catbird handled diagnostic")
      #expect(sanitized.extra == nil)
    }
  }

  @Test("The sanitizer drops a class or code it does not recognize")
  @MainActor  // Sentry reads UIApplication state when it builds an event.
  func sanitizerDropsUnknownValues() {
    let event = Event(level: .error)
    event.tags = [
      "category": "Petrel.Authentication",
      "gateway_signin.failure": "did:plc:ewvi7nxzyoun6zhxrhs64oiz",
      "gateway_signin.code": "https://catbird.blue/oauth/callback?code=abc"
    ]
    #expect(GlitchTipEventSanitizer.sanitize(event).tags == ["category": "Petrel.Authentication"])
  }
  #endif

  // MARK: - The callback handler

  @Test("A refused address shows the VPN message and sends exactly one diagnostic")
  @MainActor
  func refusedAddressIsShownAndReportedOnce() async throws {
    let reports = ReportBox()
    let manager = try await Self.makeManager(reports: reports) { _, _ in throw Petrel.NetworkError.securityViolation }
    manager.updateState(.authenticating(progress: .waitingForCallback))

    await #expect(throws: Catbird.AuthError.gatewaySignInFailed(.preflightAddressRefused)) {
      try await manager.handleGatewayCallback(Self.callback)
    }

    #expect(manager.state == .error(message: GatewaySignInFailure.preflightAddressRefused.userFacingMessage))
    #expect(reports.all == [.init(name: .preflightAddressRefused)])
  }

  @Test("A transport failure wrapped by Petrel reports its URLError code")
  @MainActor
  func wrappedTransportFailureIsReportedWithItsCode() async throws {
    let reports = ReportBox()
    let manager = try await Self.makeManager(reports: reports) { _, _ in
      throw GatewayError.networkError(URLError(.secureConnectionFailed))
    }

    await #expect(throws: Catbird.AuthError.gatewaySignInFailed(.transport(urlErrorCode: NSURLErrorSecureConnectionFailed))) {
      try await manager.handleGatewayCallback(Self.callback)
    }

    #expect(reports.all == [.init(name: .transportError, code: NSURLErrorSecureConnectionFailed)])
  }

  @Test("A callback with no saved sign-in is reported, and the sign-in in flight is left alone")
  @MainActor
  func missingSavedSignInIsReportedWithoutCancellingTheFlow() async throws {
    // No override: this runs Petrel's real callback handling against an empty store.
    let reports = ReportBox()
    let manager = try await Self.makeManager(reports: reports, handleOAuthCallback: nil)
    manager.updateState(.authenticating(progress: .waitingForCallback))

    await #expect(throws: Catbird.AuthError.gatewaySignInFailed(.pendingStateMissing)) {
      try await manager.handleGatewayCallback(Self.callback)
    }

    guard case .authenticating = manager.state else {
      Issue.record("Expected the sign-in in flight to be left alone, got \(manager.state)")
      return
    }
    #expect(reports.all == [.init(name: .pendingStateMissing)])
    #expect(
      AuthenticationManager.userFacingMessage(for: Catbird.AuthError.gatewaySignInFailed(.pendingStateMissing))
        == "Catbird couldn’t find the sign-in you started. Start again."
    )
  }

  @Test("A cancelled callback sends no diagnostic")
  @MainActor
  func cancellationIsNotReported() async throws {
    let reports = ReportBox()
    let manager = try await Self.makeManager(reports: reports) { _, _ in throw CancellationError() }

    await #expect(throws: Catbird.AuthError.cancelled) {
      try await manager.handleGatewayCallback(Self.callback)
    }

    #expect(reports.all.isEmpty)
  }

  @Test("A request cancelled in flight counts as a cancellation, not a connection failure")
  @MainActor
  func requestCancelledInFlightIsNotReported() async throws {
    let reports = ReportBox()
    // Cancelling the callback task makes the gateway request fail with the transport's own
    // "cancelled" code, which Petrel wraps like any other request error.
    let manager = try await Self.makeManager(reports: reports) { _, _ in
      withUnsafeCurrentTask { $0?.cancel() }
      throw GatewayError.networkError(URLError(.cancelled))
    }

    let outcome = await Task { @MainActor () -> Catbird.AuthError? in
      do {
        try await manager.handleGatewayCallback(Self.callback)
        return nil
      } catch {
        return error as? Catbird.AuthError
      }
    }.value

    #expect(outcome == .cancelled)
    #expect(reports.all.isEmpty)
  }

  @Test("An error thrown out of a cancelled callback task is a cancellation whatever its type")
  func cancelledTaskIsACancellation() async {
    let outcome = await Task { () -> Catbird.AuthError in
      withUnsafeCurrentTask { $0?.cancel() }
      return AuthenticationManager.callbackFailure(from: URLError(.timedOut), isGatewayCallback: true)
    }.value

    #expect(outcome == .cancelled)
    #expect(GatewaySignInFailureClass(outcome) == nil)
    // The same error outside a cancelled task is still a failure.
    #expect(AuthenticationManager.callbackFailure(from: URLError(.timedOut), isGatewayCallback: true) != .cancelled)
  }

  // MARK: - Harness

  private static let callback = URL(
    string: "https://catbird.blue/oauth/callback?code=code_1234567890123456789012345678901234567&state=never_started"
  )!

  private final class ReportBox: Sendable {
    private let reports = OSAllocatedUnfairLock(initialState: [GatewaySignInFailureClass]())
    var all: [GatewaySignInFailureClass] { reports.withLock { $0 } }
    func add(_ report: GatewaySignInFailureClass) { reports.withLock { $0.append(report) } }
  }

  @MainActor
  private static func makeManager(
    reports: ReportBox,
    handleOAuthCallback: (@Sendable (ATProtoClient, URL) async throws -> Void)?
  ) async throws -> AuthenticationManager {
    let client = try await ATProtoClient(
      oauthConfig: OAuthConfig(
        clientId: "test-client",
        redirectUri: "https://catbird.blue/oauth/callback",
        scope: "atproto"
      ),
      namespace: "blue.catbird.test.gateway.failure.\(UUID().uuidString)",
      authMode: .gateway(try CatbirdGatewayConfiguration.petrelGateway(origin: URL(string: "https://api.catbird.blue")!))
    )
    var overrides = AuthenticationDependencyOverrides()
    overrides.handleOAuthCallback = handleOAuthCallback
    overrides.reportGatewaySignInFailure = { reports.add($0) }
    let manager = AuthenticationManager(dependencyOverrides: overrides)
    manager.setClientForTesting(client)
    return manager
  }
}
