import Foundation
import OSLog
import Petrel

/// What a failed gateway sign-in callback is reported as: a fixed class name and, for two
/// classes, a number. Nothing here can hold an account, handle, URL, code or nonce.
struct GatewaySignInFailureClass: Equatable, Sendable {
  enum Name: String, CaseIterable, Sendable {
    /// The app's address safety check refused the sign-in server before anything was sent.
    case preflightAddressRefused = "preflight_address_refused"
    /// The address safety check refused a later request or the connection's peer.
    case connectionAddressRefused = "connection_address_refused"
    case hostLookupFailed = "host_lookup_failed"
    /// `code` is the `URLError` code when the system gave one.
    case transportError = "transport_error"
    /// `code` is the HTTP status.
    case httpStatus = "http_status"
    case pendingStateMissing = "pending_state_missing"
    case pendingStateExpired = "pending_state_expired"
    case pendingStateUnreadable = "pending_state_unreadable"
    case callbackMalformed = "callback_malformed"
    case callbackRejected = "callback_rejected"
    case sessionUnusable = "session_unusable"
    case timeout = "timeout"
    case clientUnavailable = "client_unavailable"
    case accountUnconfirmed = "account_unconfirmed"
    case credentialsRejected = "credentials_rejected"
    case unclassified = "unclassified"
  }

  /// Tag keys the telemetry sanitizer lets through for this event. Sentry caps keys at 32 characters.
  static let classTag = "gateway_signin.failure"
  static let codeTag = "gateway_signin.code"

  let name: Name
  let code: Int?

  // Labelled on purpose: `Name` and `GatewaySignInFailure` share case names, so an unlabelled
  // `init(.pendingStateMissing)` would pick the wrong initializer.
  init(name: Name, code: Int? = nil) {
    self.name = name
    self.code = code
  }

  /// The class for a failed callback, or `nil` for a cancellation, which is not a failure.
  init?(_ error: AuthError) {
    switch error {
    case .cancelled:
      return nil
    case .gatewaySignInFailed(let failure):
      self.init(failure)
    case .timeout:
      self.init(name: .timeout)
    case .clientNotInitialized:
      self.init(name: .clientUnavailable)
    case .invalidUserDID:
      self.init(name: .accountUnconfirmed)
    case .invalidCredentials:
      self.init(name: .credentialsRejected)
    case .invalidSession:
      self.init(name: .sessionUnusable)
    case .invalidCallbackURL:
      self.init(name: .callbackMalformed)
    case .badResponse(let status):
      self.init(name: .httpStatus, code: status)
    case .networkError(let underlying), .unknown(let underlying):
      self.init(underlying: underlying)
    case .accountSwitchInProgress, .databaseDrainFailed, .invalidHandle:
      self.init(name: .unclassified)
    }
  }

  init(_ failure: GatewaySignInFailure) {
    switch failure {
    case .preflightAddressRefused: self.init(name: .preflightAddressRefused)
    case .connectionAddressRefused: self.init(name: .connectionAddressRefused)
    case .hostLookupFailed: self.init(name: .hostLookupFailed)
    case .transport(let urlErrorCode): self.init(name: .transportError, code: urlErrorCode)
    case .httpStatus(let status): self.init(name: .httpStatus, code: status)
    case .pendingStateMissing: self.init(name: .pendingStateMissing)
    case .pendingStateExpired: self.init(name: .pendingStateExpired)
    case .pendingStateUnreadable: self.init(name: .pendingStateUnreadable)
    case .callbackMalformed: self.init(name: .callbackMalformed)
    case .callbackRejected: self.init(name: .callbackRejected)
    case .sessionUnusable: self.init(name: .sessionUnusable)
    }
  }

  /// An error that reached the callback handler without a gateway reading, such as one thrown
  /// while the client re-initializes after sign-in.
  private init(underlying: Error) {
    if let failure = GatewaySignInFailure(underlying) {
      self.init(failure)
    } else if let urlError = underlying as? URLError {
      self.init(name: .transportError, code: urlError.code.rawValue)
    } else if (underlying as NSError).domain == NSURLErrorDomain {
      self.init(name: .transportError, code: (underlying as NSError).code)
    } else if let carrier = underlying as? HTTPStatusCarrying {
      self.init(name: .httpStatus, code: carrier.httpStatusCode)
    } else {
      self.init(name: .unclassified)
    }
  }

  /// The only data the report carries besides its fixed message and category.
  var tags: [String: String] {
    var tags = [Self.classTag: name.rawValue]
    if let code { tags[Self.codeTag] = String(code) }
    return tags
  }

  /// One line for the local log. Safe to mark public: a class name and a number.
  var logLine: String {
    code.map { "\(name.rawValue) code=\($0)" } ?? name.rawValue
  }

  /// Whether `value` is one this type could have produced for `key`. The sanitizer keeps a
  /// tag only when this is true, so free text can never ride along under these keys.
  static func isReportable(tag key: String, value: String) -> Bool {
    switch key {
    case classTag:
      return Name(rawValue: value) != nil
    case codeTag:
      // URLError codes are small negative integers; HTTP statuses are three digits.
      guard let code = Int(value), String(code) == value else { return false }
      return (-9999...999).contains(code)
    default:
      return false
    }
  }
}

enum GatewaySignInTelemetry {
  private static let logger = Logger(subsystem: "blue.catbird", category: "Authentication")

  /// Logs and sends the one diagnostic for a failed gateway sign-in callback.
  @Sendable
  static func report(_ failureClass: GatewaySignInFailureClass) {
    // Public on purpose: a device log or sysdiagnose then names the failed step.
    logger.error("AUTH_GATEWAY_CALLBACK_FAILED class=\(failureClass.logLine, privacy: .public)")
    SentryService.captureEvent(
      message: "Gateway sign-in callback failed",
      level: "error",
      category: "Petrel.Authentication",
      tags: failureClass.tags
    )
  }
}
