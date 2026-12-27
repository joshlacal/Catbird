import CatbirdMLSCore
import Foundation
import Petrel
import PetrelCatbird
import Testing

@testable import Catbird

@Suite("Circle story viewing")
struct CircleStoryViewingTests {
  private func listing(_ stories: CircleStory...) async throws -> StoryHarness {
    let harness = StoryHarness()
    await harness.transport.setListed(stories)
    try await harness.service.refresh()
    return harness
  }

  @Test("The clock follows the server and a monotonic source only")
  func clock() {
    let time = ManualMonotonic()
    let clock = CircleStoryClock(monotonic: { time.now })
    #expect(clock.now() == nil)
    clock.sync(serverTime: StoryFixtures.serverStart)
    time.advance(90)
    #expect(clock.now() == StoryFixtures.serverStart.addingTimeInterval(90))
  }

  @Test("A listed record's sealed object is cut out byte for byte")
  func parsing() throws {
    let entry = """
      {"uri":"at://did:plc:alice/blue.catbird.circle.story/3a","cid":"\(StoryFixtures.cid)",
      "author":{"did":"did:plc:alice","handle":"alice.test"},
      "circle":{"uri":"\(StoryFixtures.space.uriString())","circleId":"3l7familycirc","name":"Close",
      "owner":"did:plc:alice"},
      "record":{"circleId":"3l7familycirc","createdAt":"2027-01-01T00:00:00.000Z",
      "expiresAt":"2027-01-02T00:00:00.000Z","sealed":\(StoryFixtures.sealedJSON),"picture":{}}}
      """
    let foreign = entry.replacingOccurrences(of: "at://did:plc:alice/", with: "at://did:plc:bob/")
    let body = "{\"serverTime\":\"2027-01-01T00:00:01.000Z\",\"stories\":[\(entry),\(foreign),{}]}"
    let page = try CircleStoryRecord.page(fromResponse: Data(body.utf8))
    #expect(page.stories.count == 1)
    #expect(page.stories.first?.sealedJSON == StoryFixtures.sealedJSON)
    #expect(page.stories.first?.createdAt == "2027-01-01T00:00:00.000Z")
  }

  @Test("Opening passes the record's strings and server time, without photo support")
  func open() async throws {
    let story = StoryFixtures.story("3a")
    let harness = try await listing(story)
    let picture = try await harness.service.open(story, maxPixelSize: 100)
    #expect(picture.image.size.height > picture.image.size.width)
    let call = try #require(await harness.crypto.opened.first)
    #expect(call.story.sealedJSON == StoryFixtures.sealedJSON)
    #expect(call.story.createdAt == story.createdAt)
    #expect(call.now == StoryFixtures.serverStart)
    #expect(await harness.transport.calls.suffix(2) == ["get", "media"])
  }

  @Test("Failures are told apart")
  func failures() async throws {
    let story = StoryFixtures.story("3a")
    let harness = try await listing(story)
    await harness.crypto.setOpenError(CircleCryptoError.untrusted("x"))
    await #expect(throws: CircleStoryError.unverifiable) {
      try await harness.service.open(story, maxPixelSize: 100)
    }
    await harness.crypto.setOpenError(CircleCryptoError.unavailable("x"))
    await #expect(throws: CircleStoryError.network) {
      try await harness.service.open(story, maxPixelSize: 100)
    }
    await harness.crypto.setOpenError(nil)
    await harness.transport.fail(.get, ATProtoXRPCError(error: "NotFound", message: nil, statusCode: 400))
    await #expect(throws: CircleStoryError.ended) { try await harness.service.open(story, maxPixelSize: 100) }
    await harness.crypto.setUnreadable()
    await #expect(throws: CircleStoryError.postedBeforeYouCouldRead) {
      try await harness.service.open(story, maxPixelSize: 100)
    }
  }

  @Test("A story that ended by the server's clock is not opened or listed")
  func expiry() async throws {
    let story = StoryFixtures.story("3a", endsIn: 60)
    let harness = try await listing(story)
    #expect(await harness.service.snapshot().stories.count == 1)
    harness.time.advance(61)
    #expect(await harness.service.snapshot().stories.isEmpty)
    await harness.transport.setServerTime(StoryFixtures.serverStart.addingTimeInterval(61))
    await #expect(throws: CircleStoryError.ended) { try await harness.service.open(story, maxPixelSize: 100) }
    #expect(await harness.transport.count(.media) == 0)
  }

  @Test("Switching accounts empties the cache and cancels an open")
  func accountSwitch() async throws {
    let story = StoryFixtures.story("3a")
    let harness = try await listing(story)
    await harness.transport.on(.media) { harness.switchAccount() }
    await #expect(throws: CancellationError.self) { try await harness.service.open(story, maxPixelSize: 100) }
    #expect(await harness.service.snapshot().stories.isEmpty)
  }

  @Test("Seen stories are remembered and pruned once they end")
  func seen() async throws {
    let short = StoryFixtures.story("3a", endsIn: 60)
    let long = StoryFixtures.story("3b")
    let harness = try await listing(short, long)
    await harness.service.markSeen(short)
    await harness.service.markSeen(long)
    await harness.transport.setServerTime(StoryFixtures.serverStart.addingTimeInterval(120))
    try await harness.service.refresh()
    #expect(Set(harness.store.seen.keys) == [long.id])
  }

  @Test("Delete ends first, then deletes the record, and retries both")
  func delete() async throws {
    let story = StoryFixtures.story("3a")
    let harness = try await listing(story)
    await harness.transport.fail(.end, URLError(.timedOut))
    try await harness.service.delete(story)
    #expect(await harness.transport.calls.suffix(3) == ["end", "end", "delete"])
    #expect(harness.store.pending.isEmpty)
    #expect(await harness.service.snapshot().stories.isEmpty)
  }

  @Test("A delete that cannot end the story says so and keeps trying")
  func deleteOffline() async throws {
    let story = StoryFixtures.story("3a")
    let harness = try await listing(story)
    let down = URLError(.timedOut)
    await harness.transport.fail(.end, down, down, down)
    await #expect(throws: CircleStoryError.network) { try await harness.service.delete(story) }
    #expect(await harness.transport.count(.delete) == 0)
    try await harness.service.refresh()
    #expect(await harness.transport.count(.delete) == 1)
    #expect(harness.store.pending.isEmpty)
  }

  @Test("The owner's refresh deletes records of ended stories only")
  func cleanup() async throws {
    let harness = StoryHarness()
    let ended = try CircleStoryRecord.storyURI(authorDID: StoryFixtures.alice, rkey: "3old")
    let running = try CircleStoryRecord.storyURI(authorDID: StoryFixtures.alice, rkey: "3new")
    await harness.transport.setStored([
      .init(story: ended, endsAt: StoryFixtures.serverStart.addingTimeInterval(-1)),
      .init(story: running, endsAt: StoryFixtures.serverStart.addingTimeInterval(60))
    ])
    try await harness.service.refresh()
    #expect(await harness.transport.stored.map(\.story) == [running])
  }

  @Test("Rings put muted Circles last and never show them as unseen")
  func rings() {
    let muted = StoryFixtures.summary(StoryFixtures.space, name: "Muted", muted: true)
    let snapshot = CircleStorySnapshot(
      isSupported: true,
      stories: [StoryFixtures.story("3a", circle: muted), StoryFixtures.story("3b", circle: StoryFixtures.other)],
      seen: [])
    let rings = CircleStoryRing.rings(from: snapshot)
    #expect(rings.map(\.circle.name) == ["Work", "Muted"])
    #expect(rings.map(\.hasUnseen) == [true, false])
  }
}

@Suite("Circle story viewer")
@MainActor
struct CircleStoryViewerTests {
  private final class Viewing: CircleStoryViewing, @unchecked Sendable {
    let accountDID = StoryFixtures.alice
    var now = StoryFixtures.serverStart
    var opened: [String] = []
    var seen: [String] = []
    var failures: [String: CircleStoryError] = [:]
    private let lock = NSLock()

    func serverNow() -> Date? { now }
    func open(_ story: CircleStory, maxPixelSize: Int) async throws -> CircleStoryImage {
      lock.withLock { opened.append(story.uri.recordKey ?? "") }
      if let failure = failures[story.uri.recordKey ?? ""] { throw failure }
      return CircleStoryImage(image: PlatformImage(data: StoryFixtures.jpeg)!, alt: nil)
    }
    func markSeen(_ story: CircleStory) async { seen.append(story.uri.recordKey ?? "") }
    func delete(_ story: CircleStory) async throws {}
  }

  private let stories = [
    StoryFixtures.story("3a"), StoryFixtures.story("3b"),
    StoryFixtures.story("3c", circle: StoryFixtures.other)
  ]

  private func viewer(_ viewing: Viewing, notifications: NotificationCenter = .init()) async -> CircleStoryViewerModel {
    let model = CircleStoryViewerModel(
      stories: stories, startAt: 0, service: viewing, maxPixelSize: 100, notifications: notifications)
    await model.settle()
    return model
  }

  private func isShowing(_ model: CircleStoryViewerModel) -> Bool {
    if case .showing = model.phase { true } else { false }
  }

  @Test("Loads the shown story and one ahead, and no more")
  func preload() async throws {
    let viewing = Viewing()
    let model = await viewer(viewing)
    #expect(isShowing(model))
    try await Task.sleep(for: .milliseconds(20))
    #expect(viewing.opened.sorted() == ["3a", "3b"])
    model.next()
    await model.settle()
    try await Task.sleep(for: .milliseconds(20))
    #expect(viewing.opened.sorted() == ["3a", "3b", "3c"])
    #expect(viewing.seen == ["3a", "3b"])
  }

  @Test("Advances after six seconds unless held, covered or with VoiceOver")
  func advance() async {
    let model = await viewer(Viewing())
    model.setHolding(true)
    model.tick(elapsed: 7)
    model.setHolding(false)
    model.setActive(false)
    model.tick(elapsed: 7)
    model.setActive(true)
    model.advancesAutomatically = false
    model.tick(elapsed: 7)
    #expect(model.index == 0 && model.progress == 0)
    model.advancesAutomatically = true
    model.tick(elapsed: 3)
    #expect(model.progress == 0.5)
    model.tick(elapsed: 3)
    #expect(model.index == 1 && model.progress == 0)
  }

  @Test("Time the app spent suspended does not count as viewing time")
  func suspended() async {
    let model = await viewer(Viewing())
    model.tick(elapsed: 3)
    let progress = model.progress
    model.tick(after: .seconds(60))
    #expect(model.index == 0 && model.progress == progress)
    model.tick(after: .milliseconds(500))
    #expect(model.progress > progress)
  }

  @Test("Segments count one Circle, then the next Circle, then close")
  func segments() async {
    let model = await viewer(Viewing())
    #expect(model.segmentCount == 2 && model.segmentIndex == 0)
    model.next()
    model.next()
    #expect(model.segmentCount == 1 && model.segmentIndex == 0)
    model.next()
    #expect(model.isClosed)
  }

  @Test("A story that ends while shown is dropped and does not block moving on")
  func expiry() async {
    let viewing = Viewing()
    let model = await viewer(viewing)
    viewing.now = StoryFixtures.serverStart.addingTimeInterval(3601)
    model.tick(elapsed: 0)
    guard case .failed(.ended) = model.phase else {
      Issue.record("expected ended")
      return
    }
    model.next()
    #expect(model.index == 1)
  }

  @Test("A failed load shows why and can be retried")
  func retry() async {
    let viewing = Viewing()
    viewing.failures["3a"] = .network
    let model = await viewer(viewing)
    guard case .failed(.network) = model.phase else {
      Issue.record("expected a network failure")
      return
    }
    viewing.failures = [:]
    model.retry()
    await model.settle()
    #expect(isShowing(model))
  }

  @Test("Closes on account switch and on Circle deletion")
  func teardown() async throws {
    let center = NotificationCenter()
    let model = await viewer(Viewing(), notifications: center)
    center.post(name: .circleAccountInvalidated, object: nil, userInfo: ["accountDID": StoryFixtures.alice])
    try await Task.sleep(for: .milliseconds(50))
    #expect(model.isClosed)

    let second = await viewer(Viewing(), notifications: center)
    center.post(name: .circleDeleted, object: nil, userInfo: ["spaceURI": StoryFixtures.space.uriString()])
    try await Task.sleep(for: .milliseconds(50))
    #expect(second.isClosed)
  }

  @Test("Delete Story moves on to the next one")
  func delete() async {
    let model = await viewer(Viewing())
    await model.deleteCurrent()
    #expect(model.stories.count == 2)
    #expect(model.current?.uri.recordKey == "3b")
  }

  @Test("Spacebar pause toggles timer, resets on next story, and coordinates with reply/ALT focus")
  func manualPauseAndReplyCoordination() async {
    let model = await viewer(Viewing())
    #expect(!model.isManuallyPaused && !model.isPaused)

    model.togglePause()
    #expect(model.isManuallyPaused && model.isPaused)
    model.tick(elapsed: 7)
    #expect(model.index == 0 && model.progress == 0)

    // Focusing reply or opening ALT while manually paused keeps playback paused after dismissing.
    model.setAsking(true)
    #expect(model.isPaused)
    model.setAsking(false)
    #expect(model.isManuallyPaused && model.isPaused)
    model.tick(elapsed: 3)
    #expect(model.progress == 0)

    // Resuming manual pause lets the 6-second timer advance again.
    model.togglePause()
    #expect(!model.isManuallyPaused && !model.isPaused)
    model.tick(elapsed: 3)
    #expect(model.progress == 0.5)

    // Focusing reply pauses playback and unfocusing resumes cleanly.
    model.setAsking(true)
    model.tick(elapsed: 5)
    #expect(model.progress == 0.5)
    model.setAsking(false)
    model.tick(elapsed: 1.5)
    #expect(model.progress == 0.75)

    // Advancing to the next story clears manual pause.
    model.togglePause()
    #expect(model.isManuallyPaused)
    model.next()
    await model.settle()
    #expect(model.index == 1 && !model.isManuallyPaused)
  }

  @Test("Private reply formatter includes Circle name and relative time without media")
  func replyFormatting() {
    let createdAt = StoryFixtures.serverStart
    let twoHoursLater = createdAt.addingTimeInterval(7200)

    let reply = CircleStoryReplyFormatter.replyMessage(
      body: "  Looks amazing!  ", circleName: "Weekend Hikers", createdAt: createdAt, now: twoHoursLater)
    #expect(reply?.contains("Weekend Hikers") == true)
    #expect(reply?.contains("Looks amazing!") == true)
    #expect(reply?.contains("2h") == true)

    let blank = CircleStoryReplyFormatter.replyMessage(
      body: "   \n ", circleName: "Weekend Hikers", createdAt: createdAt, now: twoHoursLater)
    #expect(blank == nil)

    let reaction = CircleStoryReplyFormatter.reactionMessage(
      emoji: "🔥", circleName: "Weekend Hikers", createdAt: createdAt, now: createdAt.addingTimeInterval(20))
    #expect(reaction.contains("🔥"))
    #expect(reaction.contains("Weekend Hikers"))
    #expect(reaction.contains("just now"))
  }

  @Test("A failed reply after the story changes does not restore text or show an error on the next story")
  func failedReplyAfterStoryChange() async throws {
    @MainActor final class Probe {
      var recipient: String?
      var gate: CheckedContinuation<CircleStoryReplyDelivery, any Error>?
    }

    let ownerCircle = CircleSummary(
      uri: StoryFixtures.space, circleId: try TID(tidString: "3l7familycirc"), name: "Close",
      owner: try DID(didString: StoryFixtures.bob), memberCount: 2, muted: false)
    // Intentionally give the listing a different author DID than circle.owner to verify owner routing.
    let first = StoryFixtures.story("3a", circle: ownerCircle)
    let second = StoryFixtures.story("3b", circle: StoryFixtures.other)

    let replyModel = CircleStoryReplyModel(storyID: first.id)
    #expect(!replyModel.holdsPlayback)

    replyModel.draft = "Love this photo!"
    #expect(replyModel.holdsPlayback)

    let probe = Probe()
    replyModel.sendTextReply(
      for: first,
      serverNow: StoryFixtures.serverStart,
      sender: { recipientDID, _ in
        probe.recipient = recipientDID
        return try await withCheckedThrowingContinuation { continuation in
          probe.gate = continuation
        }
      }
    )

    while probe.gate == nil { try await Task.sleep(for: .milliseconds(2)) }
    #expect(probe.recipient == StoryFixtures.bob)
    #expect(replyModel.isSending)
    #expect(replyModel.draft.isEmpty)
    #expect(replyModel.holdsPlayback)

    // Viewer moves on to the next story while the first reply is still in flight.
    replyModel.select(storyID: second.id)
    #expect(!replyModel.isSending)
    #expect(replyModel.draft.isEmpty)
    #expect(replyModel.errorNotice == nil)
    #expect(!replyModel.holdsPlayback)

    // The in-flight send for the first story now fails.
    probe.gate?.resume(throwing: URLError(.timedOut))
    await replyModel.settle()

    #expect(replyModel.draft.isEmpty)
    #expect(replyModel.errorNotice == nil)
    #expect(!replyModel.isSending)
    #expect(!replyModel.holdsPlayback)
  }

  @Test("A failed reply on the same story restores the draft and holds playback until dismissed")
  func failedReplyRestoresDraftOnSameStory() async {
    let first = StoryFixtures.story("3a")
    let replyModel = CircleStoryReplyModel(storyID: first.id)
    replyModel.draft = "Still here"

    replyModel.sendTextReply(
      for: first,
      serverNow: StoryFixtures.serverStart,
      sender: { _, _ in throw URLError(.notConnectedToInternet) }
    )
    await replyModel.settle()

    #expect(!replyModel.isSending)
    #expect(replyModel.draft == "Still here")
    #expect(replyModel.errorNotice != nil)
    #expect(replyModel.holdsPlayback)

    replyModel.draft = ""
    #expect(replyModel.holdsPlayback)
    replyModel.dismissError()
    #expect(!replyModel.holdsPlayback)
  }
}
