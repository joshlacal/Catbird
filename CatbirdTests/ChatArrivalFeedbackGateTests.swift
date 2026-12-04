import Foundation
import Testing
@testable import Catbird

@Suite("Chat arrival feedback gate")
struct ChatArrivalFeedbackGateTests {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)

  @Test("Nothing chirps while the chat loads, however recent the messages")
  func silentWhileLoading() {
    let gate = ChatArrivalFeedbackGate()
    #expect(!gate.shouldSignal(incomingSentAt: [now], now: now))
  }

  @Test("A message that arrives once the chat is live chirps")
  func signalsLiveArrival() {
    var gate = ChatArrivalFeedbackGate()
    gate.markInitialLoadComplete()
    #expect(gate.shouldSignal(incomingSentAt: [now.addingTimeInterval(-3)], now: now))
  }

  @Test("Backfilled history that lands after the chat is live stays silent")
  func silentForBackfill() {
    var gate = ChatArrivalFeedbackGate()
    gate.markInitialLoadComplete()
    let anHourAgo = now.addingTimeInterval(-3_600)
    let justOutsideWindow = now.addingTimeInterval(-ChatArrivalFeedbackGate.liveArrivalWindow - 1)
    #expect(!gate.shouldSignal(incomingSentAt: [anHourAgo, justOutsideWindow], now: now))
  }

  @Test("A batch chirps once if any message in it is live")
  func signalsMixedBatch() {
    var gate = ChatArrivalFeedbackGate()
    gate.markInitialLoadComplete()
    #expect(gate.shouldSignal(incomingSentAt: [now.addingTimeInterval(-3_600), now], now: now))
  }

  @Test("No incoming messages means no chirp")
  func silentForEmptyBatch() {
    var gate = ChatArrivalFeedbackGate()
    gate.markInitialLoadComplete()
    #expect(!gate.shouldSignal(incomingSentAt: [Date](), now: now))
  }

  @Test("Reopening a chat returns it to loading")
  func resetReturnsToLoading() {
    var gate = ChatArrivalFeedbackGate()
    gate.markInitialLoadComplete()
    gate.reset()
    #expect(!gate.isLive)
    #expect(!gate.shouldSignal(incomingSentAt: [now], now: now))
  }
}
