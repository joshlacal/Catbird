import Foundation
import Petrel
import Testing

@testable import Catbird

@MainActor
@Suite("Feed row preferences")
struct FeedRowPreferenceTests {
  @MainActor
  private final class Harness {
    static let viewer = "did:plc:feedbackviewer"
    static let target = FeedInteractionTarget(
      feedURI: "at://did:plc:creator/app.bsky.feed.generator/garden", generatorDID: "did:web:garden.example")
    let appState: AppState
    let outbox = FeedFeedbackOutbox()
    var target: FeedInteractionTarget? = Harness.target
    var row: CachedFeedViewPost?
    var confirm: (@MainActor () -> Void)?
    var sent: [FeedFeedbackInteraction] = []
    var timesOut = false

    init() async throws {
      let client = await ATProtoClient(baseURL: ATProtoClient.defaultBaseURL)
      appState = AppState(userDID: Self.viewer, client: client)
      row = try Self.post()
      appState.feedFeedbackManager = FeedFeedbackManager(
        accountDID: Self.viewer, accountServiceWork: AccountServiceWork(), outbox: outbox,
        transport: .init(
          authenticatedDID: { Self.viewer },
          send: { [weak self] destination, events in
            #expect(destination.accountDID == Self.viewer)
            #expect(destination.target == Self.target)
            self?.sent.append(contentsOf: events)
            if self?.timesOut == true { throw URLError(.timedOut) }
          }))
    }

    static func post(
      key: String = "one", context: String? = "session|post", request: String? = "request|1"
    ) throws -> CachedFeedViewPost {
      let post = PublicPostTestFixtures.makePostView(
        uri: try ATProtocolURI(uriString: "at://did:plc:author/app.bsky.feed.post/\(key)"),
        authorDID: try DID(didString: "did:plc:author"))
      let entry = AppBskyFeedDefs.FeedViewPost(
        post: post, reply: nil, reason: nil, feedContext: context, reqId: request)
      return try #require(CachedFeedViewPost(from: entry, feedType: "\(viewer)-feed:\(target.feedURI)"))
    }

    func preference(viewer: String? = Harness.viewer) -> FeedRowPreference? {
      guard let row else { return nil }
      return FeedRowPreference(
        post: row, target: target, viewerDID: viewer, appState: appState,
        resolve: { [weak self] in
          guard let self, let row = self.row else { return nil }
          return (row, self.target)
        },
        confirmLess: { [weak self] confirm in self?.confirm = confirm })
    }
  }

  @Test("A preview, missing provenance, a different viewer and a different post cannot offer a vote")
  func eligibility() async throws {
    let harness = try await Harness()
    let preference = try #require(harness.preference())
    let other = try Harness.post(key: "another").feedViewPost.post
    #expect(!preference.matches(other, in: harness.appState))
    #expect(harness.preference(viewer: nil) == nil)
    #expect(harness.preference(viewer: "did:plc:other") == nil)
    harness.row = try Harness.post(context: nil)
    #expect(harness.preference() == nil)
    harness.row = try Harness.post(request: "  ")
    #expect(harness.preference() == nil)
    harness.row = try Harness.post()
    harness.row?.feedType = "timeline"
    #expect(harness.preference() == nil)
    #expect(harness.outbox.queuedDestinations.isEmpty)
  }

  @Test("A changed or unavailable row blocks both an open menu and a pending confirmation")
  func rechecksBeforeSubmission() async throws {
    let harness = try await Harness()
    let mutations: [@MainActor (Harness) throws -> Void] = [
      { $0.row = nil },
      { $0.row = try Harness.post(key: "other") },
      { $0.row = try Harness.post(context: "changed") },
      { $0.row = try Harness.post(request: "request|2") },
      { $0.target = nil },
      { $0.target = FeedInteractionTarget(feedURI: Harness.target.feedURI, generatorDID: "did:web:other.example") },
      { $0.appState.isTransitioningAccounts = true }
    ]
    for change in mutations {
      harness.row = try Harness.post()
      harness.target = Harness.target
      harness.appState.isTransitioningAccounts = false
      harness.confirm = nil
      let preference = try #require(harness.preference())
      #expect(preference.submit(.less))
      let confirm = try #require(harness.confirm)
      #expect(harness.outbox.queuedDestinations.isEmpty)
      try change(harness)
      #expect(!preference.submit(.more))
      confirm()
      #expect(harness.outbox.queuedDestinations.isEmpty)
    }
    #expect(harness.sent.isEmpty)
  }

  @Test("Cancel sends nothing, and a timeout never submits the same vote a second time")
  func negativeFeedback() async throws {
    let harness = try await Harness()
    harness.timesOut = true
    let preference = try #require(harness.preference())
    #expect(preference.submit(.less))
    harness.confirm = nil
    await harness.appState.feedFeedbackManager.flushInteractions()
    #expect(harness.sent.isEmpty)
    #expect(harness.appState.toastManager.currentToast == nil)
    #expect(preference.submit(.less))
    let confirm = try #require(harness.confirm)
    confirm()
    #expect(harness.appState.toastManager.currentToast?.icon == "clock")
    await harness.appState.feedFeedbackManager.flushInteractions()
    confirm()
    #expect(harness.appState.toastManager.currentToast?.icon == "questionmark.circle")
    await harness.appState.feedFeedbackManager.flushInteractions()
    #expect(
      harness.sent == [
        FeedFeedbackInteraction(
          itemURI: "at://did:plc:author/app.bsky.feed.post/one", event: "app.bsky.feed.defs#requestLess",
          feedContext: "session|post", requestID: "request|1")
      ])
  }

  @Test("Only an acknowledged vote can display a receipt")
  func positiveFeedback() async throws {
    let harness = try await Harness()
    let preference = try #require(harness.preference())
    #expect(preference.submit(.more))
    #expect(harness.appState.toastManager.currentToast?.icon == "clock")
    await harness.appState.feedFeedbackManager.flushInteractions()
    #expect(preference.submit(.more))
    #expect(harness.appState.toastManager.currentToast?.icon == "checkmark.circle.fill")
    await harness.appState.feedFeedbackManager.flushInteractions()
    #expect(harness.sent.map(\.event) == ["app.bsky.feed.defs#requestMore"])
  }
}
