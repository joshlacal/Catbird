import SwiftUI
import Testing

@testable import Catbird

@MainActor
@Suite("Activity alerts page", .serialized, .timeLimit(.minutes(1)))
struct ActivityAlertsPageTests {
  @Test("a failed load offers another try and never says that you get alerts from nobody")
  func failedLoad() async throws {
    try await withSpokenScreenAndNoAnswers(showing: ActivitySubscriptionsView()) { screen in
      try await screen.wait(for: "Couldn’t load your subscriptions")
      #expect(screen.labels.contains("Try Again"))
      #expect(!screen.said.contains { $0.contains("subscribed to anyone") })
    }
  }
}
