import CatbirdMLSCore
import Foundation

/// The few stored system rows that are a status rather than something a person wrote.
///
/// Every row in the message store belongs to its verified sender, so these are shown with the
/// sender's name and wording fixed here. Any other row typed as a system message is an ordinary
/// message from its sender. Notices without a sender are only ever built by the app itself, from
/// engine events (`MLSSystemMessage`), and never from a stored row.
enum MLSStoredStatusLine: Equatable, Sendable {
  case historyBackup(enabled: Bool)
  /// The engine's stand-in for a message this device could not decrypt.
  case undecryptable
  /// The engine's stand-in for a message that was removed before this device received it.
  case unavailable

  private struct Frame: Decodable {
    let messageType: String
    let text: String?
    let historyBackupChange: Bool?
    let backupPolicy: Int?
    let noBackup: Bool?
  }

  init?(payloadJSON: Data) {
    guard let frame = try? JSONDecoder().decode(Frame.self, from: payloadJSON),
      frame.messageType == MLSMessageType.system.rawValue
    else { return nil }
    // The same conditions the engine applies before it acts on a backup change.
    if let enabled = frame.historyBackupChange, frame.backupPolicy == 1, frame.noBackup == true {
      self = .historyBackup(enabled: enabled)
      return
    }
    switch frame.text {
    case "message.undecryptable": self = .undecryptable
    case "message.unavailable": self = .unavailable
    default: return nil
    }
  }

  var text: String {
    switch self {
    case .historyBackup(enabled: true):
      String(
        localized: "History backup turned on",
        comment: "Encrypted chat status line, shown after the name of the person who changed the setting"
      )
    case .historyBackup(enabled: false):
      String(
        localized: "History backup turned off",
        comment: "Encrypted chat status line, shown after the name of the person who changed the setting"
      )
    case .undecryptable:
      String(
        localized: "This message couldn't be decrypted on this device",
        comment: "Encrypted chat status line, shown after the name of the message's sender"
      )
    case .unavailable:
      String(
        localized: "This message is no longer available",
        comment: "Encrypted chat status line, shown after the name of the message's sender"
      )
    }
  }
}
