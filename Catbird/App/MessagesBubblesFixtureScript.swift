#if os(iOS) && DEBUG
import Foundation

/// The local transcript for `--messages-viewport-validation-fixture
/// --messages-bubbles-fixture`: runs of one, two and three messages from each
/// side, run-breaking items (a history boundary, a system event, a tombstone and
/// timestamp separators), emoji-only and "123" messages, a failed send, and a
/// group conversation (`--messages-bubbles-direct` shows the same rows as a 1:1).
/// Every row is supplied locally; nothing is sent or fetched.
enum MessagesBubblesFixtureScript {
  static let argument = "--messages-bubbles-fixture"
  static let directArgument = "--messages-bubbles-direct"

  static let accountDID = "did:plc:messagesviewportfixture"
  static let peerDID = "did:plc:localfixturepeer"
  static let secondPeerDID = "did:plc:localfixturepeertwo"

  struct Row {
    enum Kind { case message, system, tombstone, historyBoundary }
    let id: String
    let text: String
    let senderID: String
    let senderName: String
    let sentAt: Date
    var kind: Kind = .message
    var sendState: MessageSendState = .sent

    var isOutgoing: Bool { senderID == MessagesBubblesFixtureScript.accountDID }
  }

  static var isEnabled: Bool { ProcessInfo.processInfo.arguments.contains(argument) }
  static var isGroup: Bool { !ProcessInfo.processInfo.arguments.contains(directArgument) }

  static func rows(now: Date = Date(), calendar: Calendar = .current) -> [Row] {
    let today = calendar.startOfDay(for: now)
    let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today.addingTimeInterval(-86_400)
    func morning(_ minute: Int) -> Date { yesterday.addingTimeInterval(TimeInterval((9 * 60 + minute) * 60)) }
    func recent(_ minutesAgo: Int) -> Date { now.addingTimeInterval(TimeInterval(-minutesAgo * 60)) }

    func me(_ id: String, _ text: String, _ at: Date, _ state: MessageSendState = .sent) -> Row {
      Row(id: id, text: text, senderID: accountDID, senderName: "Local viewer", sentAt: at, sendState: state)
    }
    func peer(_ id: String, _ text: String, _ at: Date) -> Row {
      Row(id: id, text: text, senderID: peerDID, senderName: "Local peer", sentAt: at)
    }
    func second(_ id: String, _ text: String, _ at: Date) -> Row {
      Row(id: id, text: text, senderID: secondPeerDID, senderName: "Second peer", sentAt: at)
    }

    return [
      Row(id: "hb-bubbles", text: "Earlier messages are not on this device", senderID: "", senderName: "",
          sentAt: morning(0), kind: .historyBoundary),
      peer("bubble-1", "Morning! Are we still on for lunch?", morning(10)),
      me("bubble-2", "Yes!", morning(11)),
      me("bubble-3", "Noon at the usual place?", morning(11)),
      me("bubble-4", "I can book a table if it gets busy. It was packed last week and we waited twenty minutes.",
         morning(12)),
      Row(id: "bubble-5", text: "Second peer joined the chat", senderID: "", senderName: "",
          sentAt: morning(13), kind: .system),
      second("bubble-6", "Count me in", morning(14)),
      second("bubble-7", "123", morning(14)),
      peer("bubble-8", "👍🏽", morning(15)),
      Row(id: "bubble-9", text: "", senderID: peerDID, senderName: "Local peer", sentAt: morning(15),
          kind: .tombstone),
      peer("bubble-10", "See you there", morning(16)),
      me("bubble-11", "👨‍👩‍👧🇺🇸🇨🇦", recent(40)),
      me("bubble-12", "hi 👍", recent(40)),
      peer("bubble-13", "Running late, sorry", recent(39)),
      peer("bubble-14", "Ten minutes", recent(39)),
      me("bubble-15", "Ordering for you", recent(38), .failed("Network unavailable")),
      me("bubble-16", "No rush", recent(15)),
      peer("bubble-17", "K", recent(14))
    ]
  }
}
#endif
