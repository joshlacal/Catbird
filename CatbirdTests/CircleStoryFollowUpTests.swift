import CatbirdMLSCore
import Foundation
import Network
import Petrel
import Testing

@testable import Catbird

/// Answers every request on a loopback port with `size` zero bytes.
private final class BytesServer: @unchecked Sendable {
  private let listener: NWListener

  init(size: Int) async throws {
    let parameters = NWParameters.tcp
    parameters.requiredInterfaceType = .loopback
    listener = try NWListener(using: parameters, on: .any)
    let queue = DispatchQueue(label: "story-bytes-server")
    listener.newConnectionHandler = { connection in
      connection.start(queue: queue)
      connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { _, _, _, _ in
        let head =
          "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\n"
          + "Content-Length: \(size)\r\nConnection: close\r\n\r\n"
        connection.send(
          content: Data(head.utf8) + Data(count: size), isComplete: true,
          completion: .contentProcessed { _ in })
      }
    }
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      listener.stateUpdateHandler = { [listener] state in
        guard case .ready = state else { return }
        listener.stateUpdateHandler = nil
        continuation.resume()
      }
      listener.start(queue: queue)
    }
  }

  var url: URL { URL(string: "http://127.0.0.1:\(listener.port?.rawValue ?? 0)")! }

  deinit { listener.cancel() }
}

/// Fails to open the named stories and remembers which were marked seen.
private final class RefusingViewing: CircleStoryViewing, @unchecked Sendable {
  let accountDID = StoryFixtures.alice
  private let failures: [String: CircleStoryError]
  private let lock = NSLock()
  private var marked: [String] = []

  init(_ failures: [String: CircleStoryError] = [:]) {
    self.failures = failures
  }

  var seen: [String] { lock.withLock { marked } }
  func serverNow() -> Date? { StoryFixtures.serverStart }
  func open(_ story: CircleStory, maxPixelSize: Int) async throws -> CircleStoryImage {
    if let failure = failures[story.uri.recordKey ?? ""] { throw failure }
    return CircleStoryImage(image: PlatformImage(data: StoryFixtures.jpeg)!, alt: nil)
  }
  func markSeen(_ story: CircleStory) async { lock.withLock { marked.append(story.uri.recordKey ?? "") } }
  func delete(_ story: CircleStory) async throws {}
}

@Suite("Circle story follow-ups")
struct CircleStoryFollowUpTests {
  private let story = StoryFixtures.story("3a")

  private func listing(encrypted: Bool = true) async throws -> StoryHarness {
    let harness = StoryHarness(encrypted: encrypted)
    await harness.transport.setListed([story])
    try await harness.service.refresh()
    return harness
  }

  private func openFailure(_ harness: StoryHarness) async -> CircleStoryError? {
    do {
      _ = try await harness.service.open(story, maxPixelSize: 100)
      return nil
    } catch {
      return error as? CircleStoryError
    }
  }

  private func forbidden() -> ATProtoXRPCError {
    ATProtoXRPCError(error: "Forbidden", message: "Circle images are not available", statusCode: 403)
  }

  /// Deletes while the service cannot be reached, through every retry.
  private func deleteOffline(_ harness: StoryHarness) async {
    let down = URLError(.timedOut)
    await harness.transport.fail(.end, down, down, down, down, down, down, down, down, down)
    await #expect(throws: CircleStoryError.network) { try await harness.service.delete(story) }
    await harness.service.retryTask?.value
  }

  @Test("A picture over the default response cap is still fetched")
  func largePicture() async throws {
    let size = 11 * 1024 * 1024
    let server = try await BytesServer(size: size)
    let transport = GatewayCircleTransport(
      client: await ATProtoClient(baseURL: server.url), repoDID: { StoryFixtures.alice },
      rawXRPC: CapturingRawXRPC())
    let data = try await transport.storyMedia(
      space: StoryFixtures.space, authorDID: try DID(didString: StoryFixtures.alice),
      cid: try CID.parse(StoryFixtures.cid))
    #expect(data.count == size)
  }

  @Test(
    "A refused picture is explained by asking for the half again",
    arguments: [("NotFound", CircleStoryError.ended), ("AccessRemoved", .accessRemoved)])
  func refusedPicture(name: String, expected: CircleStoryError) async throws {
    let harness = try await listing()
    await harness.transport.fail(.media, forbidden())
    await harness.transport.pass(.get)
    await harness.transport.fail(.get, ATProtoXRPCError(error: name, message: nil, statusCode: 400))
    #expect(await openFailure(harness) == expected)
    #expect(await harness.transport.count(.get) == 2)
  }

  @Test("A refused picture of a story that still has its half is not blamed on the connection")
  func refusedPictureOfRunningStory() async throws {
    let harness = try await listing()
    await harness.transport.fail(.media, forbidden())
    #expect(await openFailure(harness) == .couldNotLoad)
  }

  @Test(
    "Only a real connection failure is reported as one",
    arguments: [
      (URLError(.notConnectedToInternet), CircleStoryError.network), (URLError(.timedOut), .network),
      (URLError(.cannotDecodeContentData), .couldNotLoad)
    ])
  func connectionFailure(error: URLError, expected: CircleStoryError) async throws {
    let harness = try await listing()
    await harness.transport.fail(.get, error)
    #expect(await openFailure(harness) == expected)
    #expect(expected.canRetry)
  }

  @Test("Stories switched off is not reported as a connection problem")
  func switchedOff() async throws {
    let harness = try await listing()
    await harness.transport.fail(.get, ATProtoXRPCError(error: "UnsupportedPDS", message: nil, statusCode: 400))
    #expect(await openFailure(harness) == .unavailable)
  }

  @Test("A removed device is told the story cannot be verified, with nothing to retry")
  func removedDevice() async throws {
    let harness = try await listing()
    await harness.crypto.setOpenError(
      CircleCryptoError.unavailable("API error: labyrinth: device is not a member of this epoch"))
    #expect(await openFailure(harness) == .unverifiable)
  }

  @Test("A device without encrypted chat says so")
  func noEncryption() async throws {
    let harness = try await listing(encrypted: false)
    #expect(await openFailure(harness) == .encryptionUnavailable)
  }

  @Test("A delete that lands on a later refresh does not bring the story back")
  func lateDelete() async throws {
    let harness = try await listing()
    await deleteOffline(harness)
    let snapshot = try await harness.service.refresh()
    #expect(harness.store.pending.isEmpty)
    #expect(snapshot.stories.isEmpty)
  }

  @Test("An unfinished delete is finished without opening Circles")
  func resumedDelete() async throws {
    let harness = try await listing()
    await deleteOffline(harness)
    await harness.service.resumePending()
    #expect(harness.store.pending.isEmpty)
    #expect(await harness.transport.calls.suffix(2) == ["end", "delete"])
  }

  @Test("The stories of a Circle come back once a later listing has them again")
  func droppedCircle() async throws {
    let harness = try await listing()
    await harness.service.drop(space: StoryFixtures.space)
    #expect(await harness.service.snapshot().stories.isEmpty)
    let snapshot = try await harness.service.refresh()
    #expect(snapshot.stories.map(\.id) == [story.id])
  }

  @Test("A listing already on its way does not bring a dropped Circle back")
  func droppedDuringRefresh() async throws {
    let harness = try await listing()
    await harness.transport.holdNextList()
    let refresh = Task { try await harness.service.refresh() }
    for _ in 0..<200 {
      if await harness.transport.isHoldingList { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    await harness.service.drop(space: StoryFixtures.space)
    await harness.transport.releaseList()
    #expect(try await refresh.value.stories.isEmpty)
  }

  @Test(
    "A story that can never be opened counts as seen",
    arguments: [CircleStoryError.postedBeforeYouCouldRead, .unverifiable, .network, .couldNotLoad])
  @MainActor
  func neverOpenable(failure: CircleStoryError) async {
    let viewing = RefusingViewing(["3a": failure])
    let model = CircleStoryViewerModel(
      stories: [story], startAt: 0, service: viewing, maxPixelSize: 100, notifications: .init())
    await model.settle()
    #expect(viewing.seen == (failure.canRetry ? [] : ["3a"]))
  }

  @Test("Two passes over one unfinished story end it once, and both wait for it")
  func overlappingPasses() async throws {
    let harness = StoryHarness()
    harness.store.setPending(.end, story: story.id, space: story.circle.uri.uriString())
    await harness.transport.hold(.end)
    let first = Task { await harness.service.resumePending() }
    while await !harness.transport.isHolding(.end) { await Task.yield() }
    let second = Task {
      await harness.service.resumePending()
      return harness.store.pending.isEmpty
    }
    try await Task.sleep(for: .milliseconds(50))
    await harness.transport.release(.end)
    await first.value
    #expect(await second.value)
    #expect(await harness.transport.count(.end) == 1)
  }

  @Test("Deleting a story while its unconfirmed post is being looked up still ends it")
  func deleteDuringLookup() async throws {
    let harness = StoryHarness()
    let posted = StoryFixtures.story("3kstory1")
    await harness.transport.setRecord(posted.id)
    await harness.transport.hold(.exists)
    harness.store.setPending(.resolve, story: posted.id, space: posted.circle.uri.uriString())
    let lookup = Task { await harness.service.resumePending() }
    while await !harness.transport.isHolding(.exists) { await Task.yield() }
    let delete = Task { try await harness.service.delete(posted) }
    while harness.store.pending.first?.step != .endAndDelete { await Task.yield() }
    await harness.transport.release(.exists)
    await lookup.value
    try await delete.value
    #expect(await harness.transport.count(.end) == 1)
    #expect(await harness.transport.count(.delete) == 1)
    #expect(harness.store.pending.isEmpty)
  }

  @Test("Content withheld by App Lock pauses the story")
  @MainActor
  func locked() async {
    let model = CircleStoryViewerModel(
      stories: [story, StoryFixtures.story("3b")], startAt: 0, service: RefusingViewing(),
      maxPixelSize: 100, notifications: .init())
    await model.settle()
    model.setActive(sceneActive: true, contentWithheld: true)
    model.tick(elapsed: 7)
    #expect(model.isCovered)
    #expect(model.current?.uri.recordKey == "3a")
    model.setActive(sceneActive: true, contentWithheld: false)
    model.tick(elapsed: 3)
    #expect(model.progress == 0.5)
  }

  @Test("A picture edited after an unconfirmed post is not reported as posted")
  @MainActor
  func editedAfterUnconfirmed() async {
    let harness = StoryHarness()
    await harness.transport.setPublishLandsAnyway()
    let down = URLError(.timedOut)
    await harness.transport.fail(.publish, CircleStoryWriteError.unknown)
    await harness.transport.fail(.exists, down, down, down)
    let model = CircleStoryPostingModel(service: harness.service)
    model.post(jpeg: StoryFixtures.jpeg, width: 4, height: 8, to: StoryFixtures.circle)
    await model.settle()
    model.dismissFailure()

    let edited = StoryFixtures.jpeg + Data([0])
    model.post(jpeg: edited, width: 4, height: 8, to: StoryFixtures.circle)
    await model.settle()
    #expect(model.state == .failed("Your earlier picture was posted; this change was not."))
    #expect(model.canRetry)
    #expect(await harness.transport.count(.publish) == 1)

    // Asked for again, the change goes out.
    model.dismissFailure()
    model.post(jpeg: edited, width: 4, height: 8, to: StoryFixtures.circle)
    await model.settle()
    #expect(model.state == .posted)
    #expect(await harness.transport.count(.publish) == 2)
  }
}
