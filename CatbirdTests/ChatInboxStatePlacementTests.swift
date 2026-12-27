import Testing

@testable import Catbird

@Suite("Chat inbox state placement")
struct ChatInboxStatePlacementTests {
  private static let states: [UnifiedChatCoordinator.InboxLoadStatus] = [
    .loading, .empty, .fullFailure(message: "Offline")
  ]

  @Test("With no notice the state stays centered over the list", arguments: states)
  func centeredWithoutNotices(status: UnifiedChatCoordinator.InboxLoadStatus) {
    #expect(ChatInboxStatePlacement.of(status, hasNotices: false) == .overlay)
  }

  @Test("With any notice the state is a row under it", arguments: states)
  func rowUnderNotices(status: UnifiedChatCoordinator.InboxLoadStatus) {
    #expect(ChatInboxStatePlacement.of(status, hasNotices: true) == .row)
  }

  @Test("A list with conversations shows no state")
  func hiddenWithConversations() {
    for hasNotices in [false, true] {
      #expect(ChatInboxStatePlacement.of(.ready, hasNotices: hasNotices) == .hidden)
      #expect(
        ChatInboxStatePlacement.of(.partialFailure(mlsErrorMessage: "Offline"), hasNotices: hasNotices) == .hidden)
    }
  }
}
