import Observation

/// Which message shows its exact time under the bubble. At most one is open;
/// tapping it again, another bubble, or anywhere else closes it.
@MainActor
@Observable
final class ChatTimeRevealModel {
  private(set) var expandedMessageID: String?

  func isExpanded(_ messageID: String) -> Bool {
    expandedMessageID == messageID
  }

  func toggle(_ messageID: String) {
    expandedMessageID = expandedMessageID == messageID ? nil : messageID
  }

  func collapse() {
    guard expandedMessageID != nil else { return }
    expandedMessageID = nil
  }
}
