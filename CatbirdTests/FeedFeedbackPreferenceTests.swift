import Foundation
import Petrel
import Testing

@testable import Catbird

@Suite("Explicit feed preferences")
@MainActor
struct FeedFeedbackPreferenceTests {
  private let viewer = "did:plc:alice"
  private let target = FeedInteractionTarget(
    feedURI: "at://did:plc:creator/app.bsky.feed.generator/a", generatorDID: "did:web:feed.example")

  private func post(_ key: String = "one") throws -> ATProtocolURI {
    try ATProtocolURI(uriString: "at://did:plc:author/app.bsky.feed.post/\(key)")
  }

  @MainActor
  private final class Recorder {
    let work = AccountServiceWork()
    var recorded: [FeedFeedbackInteraction] = []
    var loseResponse = false
    var beforeAuthenticationReturns: (() -> Void)?
    var beforeAcknowledgment: (() -> Void)?

    func manager(viewer: String, pendingLimit: Int = 20) -> FeedFeedbackManager {
      FeedFeedbackManager(
        accountDID: viewer, accountServiceWork: work, outbox: FeedFeedbackOutbox(pendingLimit: pendingLimit),
        transport: .init(
          authenticatedDID: {
            self.beforeAuthenticationReturns?()
            return viewer
          },
          send: { _, interactions in
            self.recorded.append(contentsOf: interactions)
            self.beforeAcknowledgment?()
            if self.loseResponse { throw URLError(.timedOut) }
          }))
    }
  }

  @Test("A preview, stale viewer or missing origin cannot queue either vote")
  func requiresViewerAndOrigin() async throws {
    let recorder = Recorder()
    let manager = recorder.manager(viewer: viewer)
    let uri = try post()
    func rejects(_ feed: FeedInteractionTarget?, _ context: String?, _ request: String?, _ account: String?) {
      #expect(!manager.canSubmitPreference(target: feed, feedContext: context, reqId: request, viewerDID: account))
      let less = manager.sendShowLess(
        postURI: uri, target: feed, feedContext: context, reqId: request, viewerDID: account)
      let more = manager.sendShowMore(
        postURI: uri, target: feed, feedContext: context, reqId: request, viewerDID: account)
      #expect(less == .unavailable)
      #expect(more == .unavailable)
    }
    rejects(nil, "ctx", "req", viewer)
    rejects(target, "ctx", "req", nil)
    rejects(target, "ctx", "req", "did:plc:bob")
    for missing in [nil, "", "  \t\n"] as [String?] {
      rejects(target, missing, "req", viewer)
      rejects(target, "ctx", missing, viewer)
    }
    manager.trackPostSeen(postURI: uri, target: target)
    await manager.flushInteractions()
    #expect(recorder.recorded.map(\.event) == ["app.bsky.feed.defs#interactionSeen"])
    recorder.work.suspend()
    rejects(target, "ctx", "req", viewer)
  }

  @Test("A second tap can report confirmation only after the exact vote was acknowledged")
  func confirmationRequiresReceipt() async throws {
    let recorder = Recorder()
    let manager = recorder.manager(viewer: viewer)
    let uri = try post()
    let context = "  ctx|opaque "
    let request = " req|one "
    #expect(manager.canSubmitPreference(target: target, feedContext: context, reqId: request, viewerDID: viewer))
    func vote() -> FeedFeedbackDisposition {
      manager.sendShowMore(postURI: uri, target: target, feedContext: context, reqId: request, viewerDID: viewer)
    }
    recorder.beforeAcknowledgment = { #expect(vote() == .queued) }
    #expect(vote() == .queued)
    #expect(vote() == .queued)
    await manager.flushInteractions()
    recorder.beforeAcknowledgment = nil
    #expect(vote() == .confirmed)
    await manager.flushInteractions()
    #expect(recorder.recorded.count == 1)
    #expect(recorder.recorded.first?.feedContext == context)
    #expect(recorder.recorded.first?.requestID == request)
  }

  @Test("A lost response after acceptance cannot double-count a negative, even after refresh or switch rollback")
  func neverReplayUncertainVote() async throws {
    let recorder = Recorder()
    let manager = recorder.manager(viewer: viewer)
    let uri = try post()
    func vote(_ feed: FeedInteractionTarget, _ context: String = "ctx", _ request: String = "req")
      -> FeedFeedbackDisposition
    {
      manager.sendShowLess(postURI: uri, target: feed, feedContext: context, reqId: request, viewerDID: viewer)
    }
    #expect(vote(target) == .queued)
    recorder.loseResponse = true
    await manager.flushInteractions()
    recorder.loseResponse = false
    await manager.flushInteractions()
    #expect(vote(target) == .unconfirmed)
    recorder.work.suspend()
    manager.discardPending()
    recorder.work.resume()
    #expect(vote(target, "fresh context", "fresh request") == .unconfirmed)
    let moved = FeedInteractionTarget(feedURI: target.feedURI, generatorDID: "did:web:changed.example")
    #expect(vote(moved) == .unavailable)
    #expect(vote(moved, "other", "changed") == .unavailable)
    let misrouted = manager.sendShowMore(
      postURI: uri, target: moved, feedContext: "ctx", reqId: "req", viewerDID: viewer)
    #expect(misrouted == .unavailable)
    let other = FeedInteractionTarget(feedURI: target.feedURI + "b", generatorDID: target.generatorDID)
    #expect(vote(other) == .unavailable)
    manager.trackLike(postURI: uri, target: target)
    await manager.flushInteractions()
    #expect(
      recorder.recorded.map(\.event) == [
        "app.bsky.feed.defs#requestLess", "app.bsky.feed.defs#interactionLike"
      ])
    #expect(vote(other, "other context", "other request") == .queued)
    await manager.flushInteractions()
    #expect(recorder.recorded.count == 3)
  }

  @Test("An account switch during the last viewer check prevents dispatch")
  func switchDuringVerification() async throws {
    let recorder = Recorder()
    let manager = recorder.manager(viewer: viewer)
    let uri = try post()
    recorder.beforeAuthenticationReturns = { [weak recorder] in recorder?.work.suspend() }
    let disposition = manager.sendShowLess(
      postURI: uri, target: target, feedContext: "c", reqId: "r", viewerDID: viewer)
    #expect(disposition == .queued)
    await manager.flushInteractions()
    recorder.work.resume()
    recorder.beforeAuthenticationReturns = nil
    await manager.flushInteractions()
    #expect(recorder.recorded.isEmpty)
  }

  @Test("The outbox rejects malformed votes and bounds ambiguous history independently of passive work")
  func boundedAmbiguity() async {
    let box = FeedFeedbackOutbox(pendingLimit: 1)
    let destination = FeedFeedbackDestination(accountDID: viewer, target: target)
    func key(_ item: String, event: String = "requestLess", request: String? = "req") -> FeedFeedbackKey {
      FeedFeedbackKey(
        destination: destination,
        interaction: FeedFeedbackInteraction(
          itemURI: item, event: "app.bsky.feed.defs#\(event)", feedContext: "ctx", requestID: request))
    }
    #expect(box.enqueue(key("one", request: nil)) == .unavailable)
    #expect(box.enqueue(key("one", event: "requestMore", request: " ")) == .unavailable)
    #expect(box.enqueue(key("one")) == .queued)
    #expect(box.enqueue(key("two")) == .unavailable)
    await box.flush(destination) { _, _ in throw URLError(.timedOut) }
    #expect(box.enqueue(key("two")) == .unavailable)
    let passive = key("two", event: "interactionSeen", request: nil)
    #expect(box.enqueue(passive) == .queued)
    await box.flush(destination) { _, batch in #expect(batch == [passive.interaction]) }
    #expect(box.enqueue(key("one")) == .unconfirmed)
  }
}
