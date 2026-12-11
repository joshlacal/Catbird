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

/// Domain error types whose `errorDescription` already produces curated, localized
/// user-facing copy (for example via `String(localized:comment:)` or
/// `UserFacingError.message(for:action:)`).
///
/// Conforming to this protocol opts the error type into safe use with
/// `UserFacingError.message(for:)` and signals to `tools/design-lint` (`raw_error_copy`)
/// that its localized description does not expose raw technical errors.
protocol UserFacingLocalizedError: LocalizedError {}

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
    if case AuthenticationError.sessionExpired = error { return .signInRequired }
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

  /// A complete sentence for `action`, phrased to follow "Couldn't", e.g. `"load this post"`.
  /// Returns `nil` for cancellations, which should not be reported to the user.
  static func message(for error: Error, action: String) -> String? {
    let errorKind = kind(of: error)
    if errorKind == .cancelled {
      return nil
    }
    if let userFacing = error as? any UserFacingLocalizedError,
       let description = userFacing.errorDescription,
       !description.isEmpty
    {
      return description
    }
    switch errorKind {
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
    case .cancelled:
      return nil
    case .other:
      return String(
        localized: "Couldn’t \(action). Try again.",
        comment: "Generic failure sentence — variable is the attempted action."
      )
    }
  }

  /// Returns curated user-facing copy for a domain error conforming to `UserFacingLocalizedError`.
  /// Returns `nil` for cancellations, which should not be reported to the user.
  static func message(for error: any UserFacingLocalizedError, action: String? = nil) -> String? {
    if kind(of: error) == .cancelled {
      return nil
    }
    if let description = error.errorDescription, !description.isEmpty {
      return description
    }
    if let action {
      return message(for: error as Error, action: action)
    }
    return String(
      localized: "Something went wrong. Try again.",
      comment: "Generic fallback failure sentence when a user-facing error has no description."
    )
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
