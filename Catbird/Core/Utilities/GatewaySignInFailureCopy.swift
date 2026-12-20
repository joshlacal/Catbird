import Foundation
import Petrel

/// Plain-language copy for each way finishing a sign-in through the Catbird gateway can fail.
///
/// The sentence a person sees should tell them what to do next and, read back to support, tell
/// us which step failed. Codes stay in logs and telemetry (`GatewaySignInFailureClass`).
extension GatewaySignInFailure {
  /// True when the callback never matched a sign-in in progress here: it is a stray, a replay,
  /// or arrived too late. Whatever sign-in is in flight must be left alone.
  var leavesInFlightSignInAlone: Bool {
    switch self {
    case .callbackMalformed, .callbackRejected, .pendingStateMissing, .pendingStateExpired, .pendingStateUnreadable:
      return true
    case .preflightAddressRefused, .connectionAddressRefused, .hostLookupFailed, .transport, .httpStatus, .sessionUnusable:
      return false
    }
  }

  var userFacingMessage: String {
    switch self {
    case .preflightAddressRefused, .connectionAddressRefused:
      return String(
        localized: "Catbird blocked the connection to its sign-in server because the network address didn’t look safe. A VPN, proxy, or content blocker may be interfering. Turn it off and try again.",
        comment: "Sign-in error when the app's own address safety check refused to connect to the sign-in server."
      )
    case .hostLookupFailed:
      return Self.serverNotFoundMessage
    case .transport(let urlErrorCode):
      return Self.transportMessage(urlErrorCode: urlErrorCode)
    case .httpStatus(let status):
      return Self.statusMessage(status)
    case .pendingStateMissing, .pendingStateUnreadable:
      return String(
        localized: "Catbird couldn’t find the sign-in you started. Start again.",
        comment: "Sign-in error when the saved sign-in attempt is missing or unreadable when the browser returns."
      )
    case .pendingStateExpired:
      return String(
        localized: "That sign-in took too long and expired. Start again.",
        comment: "Sign-in error when the browser returns after the saved sign-in attempt expired."
      )
    case .sessionUnusable:
      return String(
        localized: "The sign-in server sent a response Catbird couldn’t use. Try again.",
        comment: "Sign-in error when the sign-in server's response could not be used."
      )
    case .callbackMalformed, .callbackRejected:
      return String(localized: "Sign-in didn’t finish. Try again.", comment: "Generic fallback sign-in error message.")
    }
  }

  private static var serverNotFoundMessage: String {
    String(
      localized: "Couldn’t find Catbird’s sign-in server. Check your connection, turn off any VPN or DNS filter, and try again.",
      comment: "Sign-in error when the sign-in server's name could not be looked up."
    )
  }

  private static func transportMessage(urlErrorCode: Int?) -> String {
    switch urlErrorCode {
    case NSURLErrorTimedOut:
      return String(localized: "Signing in took too long. Try again.", comment: "Sign-in error message when request times out.")
    case NSURLErrorCancelled:
      return String(localized: "Sign-in was canceled.", comment: "Sign-in message when user cancels login.")
    case NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost, NSURLErrorDataNotAllowed,
      NSURLErrorInternationalRoamingOff, NSURLErrorCallIsActive:
      return String(
        localized: "Couldn’t reach the server. Check your connection and try again.",
        comment: "Sign-in error message when offline."
      )
    case NSURLErrorCannotFindHost, NSURLErrorDNSLookupFailed:
      return serverNotFoundMessage
    case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateHasBadDate, NSURLErrorServerCertificateUntrusted,
      NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid,
      NSURLErrorClientCertificateRejected, NSURLErrorClientCertificateRequired,
      NSURLErrorAppTransportSecurityRequiresSecureConnection:
      return String(
        localized: "Couldn’t make a secure connection to Catbird’s sign-in server. A VPN, proxy, or network filter may be interfering. Turn it off and try again.",
        comment: "Sign-in error when the TLS connection to the sign-in server failed."
      )
    default:
      return String(
        localized: "Couldn’t connect to Catbird’s sign-in server. Check your connection and try again.",
        comment: "Sign-in error when the connection to the sign-in server failed for another reason."
      )
    }
  }

  private static func statusMessage(_ status: Int) -> String {
    switch status {
    case 401:
      return String(
        localized: "Catbird’s sign-in server didn’t accept this sign-in. Start again.",
        comment: "Sign-in error when the sign-in server rejected the sign-in as unauthorized."
      )
    case 429:
      return String(localized: "Too many attempts. Wait a moment and try again.", comment: "Sign-in error message when rate-limited.")
    case 500...599:
      return String(
        localized: "Catbird’s sign-in server is having trouble right now. Try again in a moment.",
        comment: "Sign-in error when the sign-in server returned a server error."
      )
    default:
      return String(
        localized: "Catbird’s sign-in server couldn’t finish signing you in. Try again.",
        comment: "Sign-in error when the sign-in server returned another error status."
      )
    }
  }
}
