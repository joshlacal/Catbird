import Foundation
import Petrel
import PetrelCatbird
import Synchronization
import Testing

@testable import Catbird

/// Answers at once, except for a delete that is being held.
private final class SlowViewing: CircleStoryViewing, @unchecked Sendable {
  let accountDID = StoryFixtures.alice
  private let gate = Mutex<CheckedContinuation<Void, Never>?>(nil)
  var holdsDelete = false
  var deleteError: (any Error)?
  /// Record keys that answer as if the reader had been removed.
  var removed: Set<String> = []

  var isDeleting: Bool { gate.withLock { $0 != nil } }
  func releaseDelete() { gate.withLock { $0.take() }?.resume() }

  func serverNow() -> Date? { StoryFixtures.serverStart }
  func open(_ story: CircleStory, maxPixelSize: Int) async throws -> CircleStoryImage {
    if removed.contains(story.uri.recordKey ?? "") { throw CircleStoryError.accessRemoved }
    return CircleStoryImage(image: PlatformImage(data: StoryFixtures.jpeg)!, alt: nil)
  }
  func markSeen(_ story: CircleStory) async {}
  func delete(_ story: CircleStory) async throws {
    if holdsDelete {
      await withCheckedContinuation { continuation in gate.withLock { $0 = continuation } }
    }
    if let deleteError { throw deleteError }
  }
}

private func until(_ condition: @escaping () async -> Bool) async {
  for _ in 0..<200 {
    if await condition() { return }
    try? await Task.sleep(for: .milliseconds(5))
  }
}

@Suite("Circle story viewer teardown and pausing")
@MainActor
struct CircleStoryViewerReviewTests {
  private let stories = [
    StoryFixtures.story("3a"), StoryFixtures.story("3b"),
    StoryFixtures.story("3c", circle: StoryFixtures.other)
  ]

  private func viewer(
    _ viewing: SlowViewing = SlowViewing(), startAt: Int = 0, notifications: NotificationCenter = .init()
  ) async -> CircleStoryViewerModel {
    let model = CircleStoryViewerModel(
      stories: stories, startAt: startAt, service: viewing, maxPixelSize: 100, notifications: notifications)
    await model.settle()
    return model
  }

  private func delete(_ space: SpaceRef, on center: NotificationCenter) async {
    center.post(name: .circleDeleted, object: nil, userInfo: ["spaceURI": space.uriString()])
    try? await Task.sleep(for: .milliseconds(50))
  }

  @Test("Deleting the next Circle drops its stories, the loaded one included")
  func laterCircleDeleted() async {
    let center = NotificationCenter()
    let model = await viewer(startAt: 1, notifications: center)
    await delete(StoryFixtures.otherSpace, on: center)
    #expect(model.stories.map(\.uri.recordKey) == ["3a", "3b"])
    #expect(model.current?.uri.recordKey == "3b")
    model.next()
    #expect(model.isClosed)
  }

  @Test("Deleting an earlier Circle keeps the current story")
  func earlierCircleDeleted() async {
    let center = NotificationCenter()
    let model = await viewer(startAt: 2, notifications: center)
    await delete(StoryFixtures.space, on: center)
    #expect(model.stories.map(\.uri.recordKey) == ["3c"])
    #expect(model.current?.uri.recordKey == "3c")
    #expect(model.segmentCount == 1)
  }

  @Test("Losing access while loading ahead takes the shown picture away")
  func accessLostAhead() async {
    let viewing = SlowViewing()
    viewing.removed = ["3b"]
    let model = await viewer(viewing)
    await until { if case .failed(.accessRemoved) = model.phase { true } else { false } }
    guard case .failed(.accessRemoved) = model.phase else {
      Issue.record("The picture is still shown: \(model.phase)")
      return
    }
  }

  @Test("Losing access to the next Circle keeps the current story")
  func laterAccessLost() async {
    let viewing = SlowViewing()
    viewing.removed = ["3c"]
    let model = await viewer(viewing, startAt: 1)
    await until { model.stories.count == 2 }
    #expect(model.stories.map(\.uri.recordKey) == ["3a", "3b"])
    guard case .showing = model.phase else {
      Issue.record("The current story went away: \(model.phase)")
      return
    }
  }

  @Test("A touch the system takes away does not leave the story paused")
  func cancelledTouch() async {
    let model = await viewer()
    model.setHolding(true)
    model.setActive(false)
    model.setActive(true)
    model.tick(elapsed: 3)
    #expect(model.progress == 0.5)
  }

  @Test("The story waits while it is being deleted, and a failure stays on it", arguments: [false, true])
  func deleting(fails: Bool) async {
    let viewing = SlowViewing()
    viewing.holdsDelete = true
    if fails { viewing.deleteError = CircleStoryError.network }
    let model = await viewer(viewing)
    let deletion = Task { await model.deleteCurrent() }
    await until { viewing.isDeleting }
    model.tick(elapsed: 7)
    model.tick(elapsed: 7)
    model.next()
    #expect(model.current?.uri.recordKey == "3a")
    viewing.releaseDelete()
    await deletion.value
    #expect(model.current?.uri.recordKey == (fails ? "3a" : "3b"))
    #expect((model.deleteFailure != nil) == fails)
  }
}

@Suite("Circle story listing and errors")
struct CircleStoryListingReviewTests {
  private func listing(_ stories: CircleStory...) async throws -> StoryHarness {
    let harness = StoryHarness()
    await harness.transport.setListed(stories)
    try await harness.service.refresh()
    return harness
  }

  @Test("The errors the lexicon declares are told apart")
  func declaredErrors() async throws {
    let story = StoryFixtures.story("3a")
    let harness = try await listing(story)
    typealias Declared = BlueCatbirdCircleGetStoryHalf.Error
    await harness.transport.fail(
      .get, ATProtoError<Declared>(error: .notFound, message: nil, statusCode: 400),
      ATProtoError<Declared>(error: .accessRemoved, message: nil, statusCode: 403))
    await #expect(throws: CircleStoryError.ended) { try await harness.service.open(story, maxPixelSize: 100) }
    await #expect(throws: CircleStoryError.accessRemoved) {
      try await harness.service.open(story, maxPixelSize: 100)
    }
    #expect(await harness.service.snapshot().stories.isEmpty)
  }

  @Test("A listing already on its way does not bring a deleted story back")
  func deletedDuringRefresh() async throws {
    let story = StoryFixtures.story("3a")
    let harness = try await listing(story)
    await harness.transport.holdNextList()
    let refresh = Task { try await harness.service.refresh() }
    await until { await harness.transport.isHoldingList }
    try await harness.service.delete(story)
    await harness.transport.releaseList()
    _ = try await refresh.value
    #expect(await harness.service.snapshot().stories.isEmpty)
  }

  @Test("A listing that answers late does not replace a newer one")
  func lateListing() async throws {
    let story = StoryFixtures.story("3a")
    let harness = StoryHarness()
    await harness.transport.holdNextList()
    let older = Task { try await harness.service.refresh() }
    await until { await harness.transport.isHoldingList }
    await harness.transport.setListed([story])
    try await harness.service.refresh()
    await harness.transport.releaseList()
    _ = try await older.value
    #expect(await harness.service.snapshot().stories.map(\.id) == [story.id])
  }

  @Test("A pull whose gesture is cancelled still shows what it fetched")
  @MainActor
  func cancelledPull() async throws {
    let harness = StoryHarness()
    let story = StoryFixtures.story("3a")
    await harness.transport.setListed([story])
    await harness.transport.holdNextList()
    let model = CircleStoryRowModel(service: harness.service, notifications: harness.notifications)
    let pull = Task { await model.load() }
    await until { await harness.transport.isHoldingList }
    try #require(await harness.transport.isHoldingList)
    pull.cancel()
    await harness.transport.releaseList()
    await pull.value
    #expect(model.rings.flatMap(\.stories).map(\.id) == [story.id])
  }

  @Test("A new story appears once the service lists it, without a refresh")
  @MainActor
  func listedLate() async throws {
    let harness = StoryHarness()
    let posted = StoryFixtures.story("3kstory1")
    await harness.transport.setListed([posted])
    await harness.transport.listNothing(times: 3)
    let row = CircleStoryRowModel(service: harness.service, notifications: harness.notifications)
    let model = CircleStoryPostingModel(service: harness.service)
    model.post(jpeg: StoryFixtures.jpeg, width: 4, height: 8, to: StoryFixtures.circle)
    await model.settle()
    #expect(model.state == .posted)
    await until { @MainActor in !row.rings.isEmpty }
    #expect(row.rings.flatMap(\.stories).map(\.id) == [posted.id])
    #expect(await harness.transport.count(.list) == 4)
  }

  @Test("Only the account that posted a story looks for it")
  func switchedBeforeListed() async {
    let harness = StoryHarness()
    let posted = StoryFixtures.story("3kstory1").uri
    let token = harness.service.currentGeneration
    harness.service.invalidate()
    await harness.service.lookFor(posted, since: token)
    #expect(await harness.transport.count(.list) == 0)
    await harness.service.lookFor(posted, since: harness.service.currentGeneration)
    #expect(await harness.transport.count(.list) > 0)
  }

  @Test("A story deleted before it was ever listed is not looked for again")
  func deletedBeforeListed() async throws {
    let harness = StoryHarness()
    let posted = StoryFixtures.story("3kstory1")
    await harness.transport.setListed([posted])
    try await harness.service.delete(posted)
    await harness.service.lookFor(posted.uri, since: harness.service.currentGeneration)
    #expect(await harness.transport.count(.list) == 0)
  }

  @Test("A ring goes when its story ends, without a refresh")
  @MainActor
  func endedRing() async throws {
    let harness = StoryHarness()
    await harness.transport.setListed([StoryFixtures.story("3a", endsIn: 1)])
    let model = CircleStoryRowModel(service: harness.service, notifications: harness.notifications)
    await model.load()
    #expect(model.rings.count == 1)
    harness.time.advance(2)
    try await Task.sleep(for: .milliseconds(1600))
    #expect(model.rings.isEmpty)
  }
}

@Suite("Circle story posting after an unconfirmed write")
@MainActor
struct CircleStoryUnconfirmedReviewTests {
  private func unconfirmed(landed: Bool) async -> (StoryHarness, CircleStoryPostingModel) {
    let harness = StoryHarness()
    if landed { await harness.transport.setPublishLandsAnyway() }
    let down = URLError(.timedOut)
    await harness.transport.fail(.publish, CircleStoryWriteError.unknown)
    await harness.transport.fail(.exists, down, down, down)
    let model = CircleStoryPostingModel(service: harness.service)
    model.post(jpeg: StoryFixtures.jpeg, width: 4, height: 8, to: StoryFixtures.circle)
    await model.settle()
    return (harness, model)
  }

  @Test("Finishing again does not post a second copy of a story that landed")
  func landed() async {
    let (harness, model) = await unconfirmed(landed: true)
    model.dismissFailure()
    model.post(jpeg: StoryFixtures.jpeg, width: 4, height: 8, to: StoryFixtures.circle)
    await model.settle()
    #expect(model.state == .posted)
    #expect(await harness.transport.count(.publish) == 1)
  }

  @Test("Finishing again posts anew when the first never landed")
  func neverLanded() async {
    let (harness, model) = await unconfirmed(landed: false)
    model.dismissFailure()
    model.post(jpeg: StoryFixtures.jpeg, width: 4, height: 8, to: StoryFixtures.circle)
    await model.settle()
    #expect(model.state == .posted)
    #expect(await harness.transport.count(.publish) == 2)
    #expect(await harness.transport.records.count == 1)
    #expect(harness.store.pending.isEmpty)
  }

  @Test("While the first cannot be looked up, nothing else is sent")
  func stillUnknown() async {
    let (harness, model) = await unconfirmed(landed: true)
    let down = URLError(.timedOut)
    await harness.transport.fail(.exists, down, down, down, down, down, down, down, down, down)
    model.dismissFailure()
    model.post(jpeg: StoryFixtures.jpeg, width: 4, height: 8, to: StoryFixtures.circle)
    await model.settle()
    #expect(await harness.transport.count(.publish) == 1)
    #expect(!model.canRetry)
  }
}
