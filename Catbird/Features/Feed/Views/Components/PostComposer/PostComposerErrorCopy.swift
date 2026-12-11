import Foundation
import Petrel

/// A non-success response while uploading an attachment for a post.
enum PostComposerUploadError: Error, HTTPStatusCarrying {
  case badResponse(Int)

  var httpStatusCode: Int {
    switch self {
    case .badResponse(let code): return code
    }
  }
}

/// How a failed post or thread submission should be handled by the composer and outbox.
enum PostComposerRetryDisposition: Equatable, Sendable {
  /// Transport, offline, timeout, rate-limit, or server 5xx failure safe to queue and retry.
  case transient
  /// Validation, auth, age-gate, blob-limit, or Circle failure that requires user intervention.
  case terminal
  /// Explicit task or request cancellation; do not enqueue or surface an error banner.
  case cancelled
}

/// Classifies posting failures into transient (queueable/retryable), terminal, or cancelled.
enum PostComposerErrorClassifier {
  private static let terminalDomains: Set<String> = [
    "ComposerEditingSession",
    "PostError",
    "ComposerMedia",
  ]

  static func classify(_ error: Error, isOffline: Bool = false) -> PostComposerRetryDisposition {
    if error is CancellationError {
      return .cancelled
    }

    if let urlError = error as? URLError {
      return classifyURLErrorCode(urlError.code.rawValue)
    }

    if let authError = error as? AuthError {
      return classifyAuthError(authError, isOffline: isOffline)
    }

    if error is PlatformAgeAccess.AccessError || error is CircleError {
      return .terminal
    }

    if error is VideoUploadFileError || error is VideoUploadSanitizationError {
      return .terminal
    }

    if let videoError = error as? VideoUploadError {
      switch videoError {
      case .processingTimeout:
        return .transient
      case .noClientAvailable, .authenticationFailed, .uploadFailed, .processingFailed,
           .tooLarge, .tooLong, .legacyTooLarge, .legacyTooLong, .unsupportedFormat,
           .uploadLimitReached:
        return .terminal
      }
    }

    if let multipartError = error as? VideoMultipartError {
      switch multipartError {
      case .startUncertain, .processingTimedOut, .transferTimedOut:
        return .transient
      case .sessionTerminal, .processingFailed, .invalidPlan, .invalidReceipt, .invalidStatus, .alreadyRunning, .ownerChanged:
        return .terminal
      }
    }

    if let transportError = error as? VideoMultipartTransportError {
      if transportError.isAuthenticationFailure || transportError.statusCode == 403 || transportError.code == "ServiceAuthDenied" {
        return .terminal
      }
      if let statusCode = transportError.statusCode {
        return classifyHTTPStatus(statusCode)
      }
      return .transient
    }

    if error is MediaPreviewLoadError {
      return .transient
    }

    let nsError = error as NSError
    if nsError.domain == NSURLErrorDomain {
      return classifyURLErrorCode(nsError.code)
    }
    if terminalDomains.contains(nsError.domain) {
      return .terminal
    }

    if let networkError = error as? Petrel.NetworkError {
      switch networkError {
      case .requestFailed:
        return .transient
      case .responseError(let statusCode), .serverError(let statusCode, _):
        return classifyHTTPStatus(statusCode)
      case .expiredToken, .authenticationRequired, .authenticationFailed, .unauthorized, .oauthManagerNotSet:
        return .terminal
      default:
        return isOffline ? .transient : .terminal
      }
    }

    if let statusCarrier = error as? HTTPStatusCarrying {
      return classifyHTTPStatus(statusCarrier.httpStatusCode)
    }

    switch UserFacingError.kind(of: error) {
    case .cancelled:
      return .cancelled
    case .offline, .timedOut, .rateLimited, .server:
      return .transient
    case .signInRequired, .notAllowed, .notFound:
      return .terminal
    case .other:
      return isOffline ? .transient : .terminal
    }
  }

  private static func classifyAuthError(_ error: AuthError, isOffline: Bool) -> PostComposerRetryDisposition {
    switch error {
    case .cancelled:
      return .cancelled
    case .timeout:
      return .transient
    case .networkError(let underlying):
      let nested = classify(underlying, isOffline: isOffline)
      return nested == .cancelled ? .cancelled : .transient
    case .badResponse(let statusCode):
      return classifyHTTPStatus(statusCode)
    case .clientNotInitialized, .invalidSession, .invalidCallbackURL, .invalidCredentials,
         .invalidUserDID, .accountSwitchInProgress, .databaseDrainFailed, .invalidHandle,
         .gatewaySignInFailed:
      return .terminal
    case .unknown(let underlying):
      return classify(underlying, isOffline: isOffline)
    }
  }

  private static func classifyURLErrorCode(_ code: Int) -> PostComposerRetryDisposition {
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
         NSURLErrorCannotLoadFromNetwork,
         NSURLErrorSecureConnectionFailed:
      return .transient
    default:
      return .terminal
    }
  }

  private static func classifyHTTPStatus(_ statusCode: Int) -> PostComposerRetryDisposition {
    switch statusCode {
    case 408, 429, 500...599:
      return .transient
    default:
      return .terminal
    }
  }
}

/// Friendly copy for failures that happen while posting from the composer.
enum PostComposerErrorCopy {
  /// Error domains whose localized descriptions are written for users.
  private static let userFacingDomains: Set<String> = ["ComposerEditingSession", "PostError"]

  /// A sentence explaining why the post or thread wasn’t sent, or `nil` for cancellations.
  static func message(for error: Error, isThread: Bool) -> String? {
    if let videoError = error as? VideoUploadError {
      return videoError.errorDescription
    }
    if let fileError = error as? VideoUploadFileError { return fileError.errorDescription }
    if let sanitizationError = error as? VideoUploadSanitizationError {
      return sanitizationError.errorDescription
    }
    if let uploadError = error as? VideoMultipartError {
      switch uploadError {
      case .startUncertain, .processingTimedOut, .transferTimedOut, .alreadyRunning, .ownerChanged:
        return uploadError.errorDescription
      case .sessionTerminal:
        return String(localized: "The previous video upload ended. Your attachment is still here; retry to start a new attempt.", comment: "Error when previous multipart video upload session ended")
      case .processingFailed(let code, _):
        if code == "pds_upload_unsupported_blob_size" {
          return String(localized: "Your account’s server can’t accept a video this large. Try a smaller video. Your draft has been kept.", comment: "Error when user's PDS rejects video blob size")
        }
        return String(localized: "The server couldn’t process this video. Your attachment is still here; retry or choose another video.", comment: "Error when server fails to transcode uploaded video")
      case .invalidPlan, .invalidReceipt, .invalidStatus:
        return String(localized: "The video service returned an unexpected response. Your attachment is still here; try again later.", comment: "Error when video service returns malformed status or receipt")
      }
    }
    if let serviceError = error as? VideoMultipartTransportError {
      if serviceError.isAuthenticationFailure || serviceError.statusCode == 403 || serviceError.code == "ServiceAuthDenied" {
        return String(localized: "Your account couldn’t authorize this video upload. Your draft has been kept.", comment: "Error when video upload authorization fails")
      }
      return String(localized: "Couldn’t upload your video. Your attachment is still here; try again later.", comment: "Generic error when video service transport fails")
    }
    if error is MediaPreviewLoadError {
      return String(localized: "Video preparation took too long. Your attachment is still here; try again when it is available on this device.", comment: "Error when loading video from Photos or iCloud times out")
    }
    let nsError = error as NSError
    if userFacingDomains.contains(nsError.domain) {
      return nsError.localizedDescription
    }
    return UserFacingError.message(
      for: error,
      action: isThread
        ? String(localized: "post your thread", comment: "Action phrase following 'Couldn't' when thread publishing fails")
        : String(localized: "send your post", comment: "Action phrase following 'Couldn't' when single post publishing fails")
    )
  }
}
