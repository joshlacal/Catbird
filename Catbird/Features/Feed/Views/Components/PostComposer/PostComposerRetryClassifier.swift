import Foundation
import Petrel

/// Classification of a posting failure to decide whether the post can be
/// queued for automatic retry or must remain in the composer for user action.
enum PostComposerErrorDisposition: Equatable, Sendable {
  /// Temporary transport, offline, timeout, rate-limit, or server (5xx) failure.
  case transient
  /// Permanent failure (auth, validation, age gate, unsupported blob size, Circle rules, etc.).
  case terminal
  /// Cooperative task or URL cancellation.
  case cancelled
}

/// Shared classifier separating transient transport errors from terminal posting failures.
enum PostComposerRetryClassifier {
  /// Error domains representing composer-local validation or ownership failures.
  private static let terminalDomains: Set<String> = [
    "PostError",
    "ComposerEditingSession",
    "ComposerMedia"
  ]

  static func classify(
    _ error: Error,
    isNetworkConnected: Bool = true
  ) -> PostComposerErrorDisposition {
    if error is CancellationError {
      return .cancelled
    }

    if let urlError = error as? URLError {
      return classifyURLErrorCode(urlError.code.rawValue)
    }

    let nsError = error as NSError
    if nsError.domain == NSURLErrorDomain {
      return classifyURLErrorCode(nsError.code)
    }

    // Explicit terminal domain / policy errors are never retried, even while offline.
    if error is PlatformAgeAccess.AccessError {
      return .terminal
    }
    if error is CircleError {
      return .terminal
    }
    if terminalDomains.contains(nsError.domain) {
      return .terminal
    }
    if error is VideoUploadFileError
      || error is VideoUploadSanitizationError
      || error is MediaPreviewLoadError {
      return .terminal
    }

    if let videoError = error as? VideoUploadError {
      switch videoError {
      case .processingTimeout:
        return .transient
      case .uploadFailed:
        return isNetworkConnected ? .terminal : .transient
      case .noClientAvailable, .authenticationFailed, .processingFailed,
           .tooLarge, .tooLong, .legacyTooLarge, .legacyTooLong,
           .unsupportedFormat, .uploadLimitReached:
        return .terminal
      }
    }

    if let multipartError = error as? VideoMultipartError {
      switch multipartError {
      case .startUncertain, .processingTimedOut, .transferTimedOut:
        return .transient
      case .sessionTerminal, .processingFailed, .invalidPlan,
           .invalidReceipt, .invalidStatus, .alreadyRunning, .ownerChanged:
        return .terminal
      }
    }

    if let transportError = error as? VideoMultipartTransportError {
      if transportError.isAuthenticationFailure
        || transportError.statusCode == 401
        || transportError.statusCode == 403
        || transportError.code == "ServiceAuthDenied" {
        return .terminal
      }
      if let statusCode = transportError.statusCode {
        return classifyHTTPStatus(statusCode)
      }
      return .transient
    }

    if let uploadError = error as? PostComposerUploadError {
      return classifyHTTPStatus(uploadError.httpStatusCode)
    }

    if let postAuthError = error as? PostManager.AuthError {
      switch postAuthError {
      case .clientNotInitialized:
        return .terminal
      case .badResponse(let code):
        return classifyHTTPStatus(code)
      }
    }

    switch UserFacingError.kind(of: error) {
    case .cancelled:
      return .cancelled
    case .offline, .timedOut, .server, .rateLimited:
      return .transient
    case .signInRequired, .notAllowed, .notFound:
      return .terminal
    case .other:
      return isNetworkConnected ? .terminal : .transient
    }
  }

  /// Whether a failed submission should be enqueued in `ComposerOutbox`.
  /// Encrypted/Circle posts remain on the existing foreground error path.
  static func shouldEnqueueForRetry(
    _ error: Error,
    destination: CircleDestination,
    isNetworkConnected: Bool
  ) -> Bool {
    guard destination == .public else { return false }
    return classify(error, isNetworkConnected: isNetworkConnected) == .transient
  }

  private static func classifyURLErrorCode(_ code: Int) -> PostComposerErrorDisposition {
    switch code {
    case NSURLErrorCancelled:
      return .cancelled
    case NSURLErrorTimedOut,
         NSURLErrorNotConnectedToInternet,
         NSURLErrorNetworkConnectionLost,
         NSURLErrorDataNotAllowed,
         NSURLErrorInternationalRoamingOff,
         NSURLErrorCannotFindHost,
         NSURLErrorCannotConnectToHost,
         NSURLErrorDNSLookupFailed,
         NSURLErrorCallIsActive,
         NSURLErrorResourceUnavailable,
         NSURLErrorBadServerResponse,
         NSURLErrorCannotLoadFromNetwork:
      return .transient
    default:
      return .terminal
    }
  }

  private static func classifyHTTPStatus(_ statusCode: Int) -> PostComposerErrorDisposition {
    switch statusCode {
    case 408, 429, 500...599:
      return .transient
    default:
      return .terminal
    }
  }
}
