import Foundation
import Petrel

/// Errors that know the HTTP status they came from.
protocol HTTPStatusCarrying {
  var httpStatusCode: Int { get }
}

extension ATProtoXRPCError: HTTPStatusCarrying {
  var httpStatusCode: Int { statusCode }
}

extension ATProtoError: HTTPStatusCarrying {
  var httpStatusCode: Int { statusCode }
}

/// Marker protocol for domain error types whose `userFacingMessage` (or `errorDescription`)
/// is guaranteed to be plain, localized user-facing copy (routing any wrapped technical errors
/// through `UserFacingError.message(for:action:)`).
///
/// Types conforming to `UserFacingDescribableError` can be passed to `UserFacingError.message(for:)`
/// or read via `.userFacingMessage` without triggering the `raw_error_copy` design lint rule.
protocol UserFacingDescribableError: LocalizedError {
  /// Plain-language, localized copy safe to display directly in UI surfaces.
  var userFacingMessage: String { get }
}

extension UserFacingDescribableError {
  var userFacingMessage: String {
    errorDescription ?? String(
      localized: "Something went wrong. Try again.",
      comment: "Fallback error copy for a user-facing domain error with no description."
    )
  }
}

/// Short, friendly copy for failures shown in alerts, toasts and empty states.
///
/// Never show `error.localizedDescription`, HTTP status codes, lexicon error names or Swift type
/// names to users; log those with `privacy: .public` where appropriate and show this instead.
enum UserFacingError {
  enum Kind: Equatable {
    case cancelled, offline, timedOut, rateLimited, notFound, notAllowed, signInRequired, server, other
  }

  static func kind(of error: Error) -> Kind {
    if error is CancellationError { return .cancelled }
    if let urlError = error as? URLError { return kind(ofURLErrorCode: urlError.code.rawValue) }
    let nsError = error as NSError
    if nsError.domain == NSURLErrorDomain { return kind(ofURLErrorCode: nsError.code) }
    if let network = error as? Petrel.NetworkError {
      switch network {
      case .responseError(let statusCode), .serverError(let statusCode, _): return kind(ofHTTPStatus: statusCode)
      case .expiredToken, .authenticationRequired, .authenticationFailed, .unauthorized, .oauthManagerNotSet: return .signInRequired
      case .requestFailed: return .offline
      default: return .other
      }
    }
    if let carrier = error as? HTTPStatusCarrying { return kind(ofHTTPStatus: carrier.httpStatusCode) }
    if let gatewayFailure = GatewaySignInFailure(error) { return kind(of: gatewayFailure) }
    return .other
  }

  /// Petrel's gateway errors wrap the transport error or status they came from; read through the wrapper.
  private static func kind(of failure: GatewaySignInFailure) -> Kind {
    switch failure {
    case .transport(let urlErrorCode?): return kind(ofURLErrorCode: urlErrorCode)
    case .httpStatus(let status): return kind(ofHTTPStatus: status)
    case .hostLookupFailed: return .offline
    case .transport(nil), .preflightAddressRefused, .connectionAddressRefused, .sessionUnusable,
      .callbackMalformed, .callbackRejected, .pendingStateMissing, .pendingStateExpired, .pendingStateUnreadable:
      return .other
    }
  }

  /// Returns the curated user-facing copy for a domain error that conforms to `UserFacingDescribableError`.
  static func message(for error: some UserFacingDescribableError) -> String {
    error.userFacingMessage
  }

  /// A complete sentence for `action`, phrased to follow "Couldn't", e.g. `"load this post"`.
  /// Returns `nil` for cancellations, which should not be reported to the user.
  static func message(for error: Error, action: String) -> String? {
    let errorKind = kind(of: error)
    if case .cancelled = errorKind {
      return nil
    }
    if let userFacing = error as? any UserFacingDescribableError {
      return userFacing.userFacingMessage
    }
    switch errorKind {
    case .cancelled:
      return nil
    case .offline:
      return String(
        localized: "Couldn’t \(action). Check your connection and try again.",
        comment: "Offline error sentence — variable is the attempted action (e.g., 'load this post')."
      )
    case .timedOut:
      return String(
        localized: "Couldn’t \(action) because the server took too long. Try again.",
        comment: "Timeout error sentence — variable is the attempted action."
      )
    case .rateLimited:
      return String(
        localized: "Couldn’t \(action) right now. Wait a moment and try again.",
        comment: "Rate-limited error sentence — variable is the attempted action."
      )
    case .notFound:
      return String(
        localized: "Couldn’t \(action). It may have been deleted.",
        comment: "Not-found error sentence — variable is the attempted action."
      )
    case .notAllowed:
      return String(
        localized: "Couldn’t \(action). You don’t have permission to do that.",
        comment: "Permission-denied error sentence — variable is the attempted action."
      )
    case .signInRequired:
      return String(
        localized: "Couldn’t \(action). Sign in again and try again.",
        comment: "Reauthentication-required error sentence — variable is the attempted action."
      )
    case .server:
      return String(
        localized: "Couldn’t \(action) because of a server problem. Try again later.",
        comment: "Server error sentence — variable is the attempted action."
      )
    case .other:
      return String(
        localized: "Couldn’t \(action). Try again.",
        comment: "Generic failure sentence — variable is the attempted action."
      )
    }
  }

  private static func kind(ofURLErrorCode code: Int) -> Kind {
    switch code {
    case NSURLErrorCancelled: return .cancelled
    case NSURLErrorTimedOut: return .timedOut
    case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorDataNotAllowed,
         NSURLErrorInternationalRoamingOff, NSURLErrorCannotFindHost, NSURLErrorCannotConnectToHost,
         NSURLErrorDNSLookupFailed, NSURLErrorCallIsActive:
      return .offline
    default: return .other
    }
  }

  private static func kind(ofHTTPStatus status: Int) -> Kind {
    switch status {
    case 401: return .signInRequired
    case 403: return .notAllowed
    case 404, 410: return .notFound
    case 408, 504: return .timedOut
    case 429: return .rateLimited
    case 500...599: return .server
    default: return .other
    }
  }
}
