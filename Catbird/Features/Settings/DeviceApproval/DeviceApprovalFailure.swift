import CatbirdMLSCore
import Foundation

/// Why approving a waiting device didn't work, in two parts: one plain sentence for the
/// person, and the engine's own words for support.
struct DeviceApprovalFailure: Equatable, Sendable {
  /// Why device approval failed, so approval surfaces can offer targeted recovery actions.
  enum Reason: Equatable, Sendable {
    case notReady
    case offline
    case deviceLimitReached
    case missingPDSRecord
    case keyMismatch
    case noLongerWaiting
    case other
  }

  /// Typed failure classification.
  let reason: Reason
  /// One plain sentence saying what went wrong and what to do.
  let message: String
  /// The underlying error text, shown only under Details.
  let detail: String?

  /// True when approval failed because the account has reached its active device limit.
  var isDeviceLimitReached: Bool { reason == .deviceLimitReached }

  init(reason: Reason = .other, message: String, detail: String? = nil) {
    self.reason = reason
    self.message = message
    let trimmed = detail?.trimmingCharacters(in: .whitespacesAndNewlines)
    self.detail = (trimmed?.isEmpty ?? true) ? nil : trimmed
  }

  /// Encrypted chat couldn't open on this device, so nothing was tried.
  static let notReady = DeviceApprovalFailure(
    reason: .notReady,
    message: String(
      localized: "Encrypted chat isn’t ready on this device yet. Try again in a moment.",
      comment: "Device approval: the encrypted chat engine is not open yet"
    )
  )

  /// Sorts a failed approval into a typed reason and a sentence that says what happened.
  ///
  /// The engine reports these cases as `MlsError` messages, so service refusal codes and
  /// message text tell them apart. Anything unrecognised gets a general sentence, with
  /// the text kept under Details.
  init(error: Error, deviceName: String) {
    if error is URLError {
      self.init(
        reason: .offline,
        message: String(
          localized: "Couldn’t reach the server. Check your connection and try again.",
          comment: "Device approval: network failure"
        ),
        detail: error.localizedDescription
      )
      return
    }
    let detail = Self.detail(for: error)
    if Self.serviceRefusalCode(for: error) == "DeviceLimitReached" {
      let message =
        ChatFailureMessage.text(forServiceCode: "DeviceLimitReached")
        ?? String(
          localized:
            "You’ve reached the maximum number of encrypted chat devices on this account. Remove an old device in Settings > Devices and try again.",
          comment: "Device approval: active device limit reached"
        )
      self.init(reason: .deviceLimitReached, message: message, detail: detail)
      return
    }
    let (reason, message) = Self.classify(detail: detail, deviceName: deviceName)
    self.init(reason: reason, message: message, detail: detail)
  }

  /// Classifies non-network, non-device-limit engine detail strings into a typed reason and message.
  private static func classify(detail: String, deviceName: String) -> (Reason, String) {
    let lowered = detail.lowercased()
    if lowered.contains("missing verified pds blue.catbird.chat.device record") {
      // The device registered with the chat server but never published its key to the
      // account's own server, so there is nothing to check its key against.
      return (
        .missingPDSRecord,
        String(
          localized: "\(deviceName) didn’t finish setting up, so it can’t be approved yet. Open \(deviceName) again to finish, or remove it in Devices.",
          comment: "Device approval: the waiting device never published its key record to the account's server. The placeholder is the device's name."
        )
      )
    } else if lowered.contains("signaturepublickey mismatch") {
      return (
        .keyMismatch,
        String(
          localized: "\(deviceName)’s key on your account doesn’t match the one it registered, so approving it isn’t safe. Remove it in Devices and set it up again.",
          comment: "Device approval: the key published on the account's server differs from the chat server's. The placeholder is the device's name."
        )
      )
    } else if lowered.contains("not found in getowndevices") {
      return (
        .noLongerWaiting,
        String(
          localized: "\(deviceName) isn’t waiting for approval anymore.",
          comment: "Device approval: the device left the waiting list before it was approved. The placeholder is the device's name."
        )
      )
    } else {
      return (
        .other,
        String(
          localized: "Couldn’t approve \(deviceName). Try again, or remove it in Devices if it keeps failing.",
          comment: "Device approval: any other failure. The placeholder is the device's name."
        )
      )
    }
  }

  /// Extracts a delivery service refusal code from an `MlsError` using `ChatFailureMessage`.
  private static func serviceRefusalCode(for error: Error) -> String? {
    guard let mlsError = error as? MlsError else { return nil }
    return ChatFailureMessage.serviceRefusalCode(in: detail(for: mlsError))
  }

  /// The engine's own text for `error`, without the Swift type wrapper.
  private static func detail(for error: Error) -> String {
    if let mlsError = error as? MlsError {
      switch mlsError {
      case .Cryptography(let message), .InvalidState(let message), .Internal(let message):
        return message
      default:
        return String(describing: mlsError)
      }
    }
    return error.localizedDescription
  }
}
