import CatbirdMLSCore
import Foundation
import Petrel

/// Names a Circle failure for the log, precisely enough to tell a lost
/// connection from a refusal or a key problem. Holds no account identifiers, no
/// addresses and no text a server chose, apart from its short error name.
enum CircleErrorLabel {
  private static let maxLength = 160

  static func text(for error: any Error) -> String {
    var parts = [String(describing: type(of: error))]
    switch error {
    case let circle as CircleError:
      parts.append(caseName(of: circle))
    case let crypto as CircleCryptoError:
      // The chat library's own words, which say what it could not reach.
      parts.append(withoutAddresses(DiagnosticBundleRedactor.redact(String(describing: crypto))))
    case let urlError as URLError:
      parts.append(String(urlError.code.rawValue))
    default:
      if let name = CircleStoryService.errorName(error) { parts.append(name.filter(\.isLetter)) }
      if let status = (error as? any HTTPStatusCarrying)?.httpStatusCode { parts.append(String(status)) }
    }
    return String(parts.joined(separator: " ").prefix(maxLength))
  }

  /// The case alone: several carry a server's text.
  private static func caseName(of error: CircleError) -> String {
    String(String(describing: error).prefix { $0 != "(" })
  }

  private static func withoutAddresses(_ text: String) -> String {
    text.replacing(#/[A-Za-z]+://[^\s"')]+/#, with: "address")
  }
}
