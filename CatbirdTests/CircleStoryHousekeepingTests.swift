import Foundation
import Petrel
import PetrelCatbird
import Testing

@testable import Catbird

@Suite("Circle story housekeeping")
struct CircleStoryHousekeepingTests {
  @Test("Interactive refresh returns active stories without waiting for background housekeeping")
  func refreshReturnsWithoutBlockingOnHousekeeping() async throws {
    let harness = StoryHarness(awaitHousekeeping: false)
    let active = StoryFixtures.story("3active")
    let ended = try CircleStoryRecord.storyURI(authorDID: StoryFixtures.alice, rkey: "3old")
    await harness.transport.setListed([active])
    await harness.transport.setStored([
      .init(story: ended, endsAt: StoryFixtures.serverStart.addingTimeInterval(-1))
    ])
    await harness.transport.hold(.listCircles)

    let snapshot = try await harness.service.refresh()
    #expect(snapshot.stories.map(\.id) == [active.id])
    #expect(await harness.transport.stored.map(\.story) == [ended])

    for _ in 0..<200 {
      if await harness.transport.isHolding(.listCircles) { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(await harness.transport.isHolding(.listCircles))
    await harness.transport.release(.listCircles)
    await harness.service.waitForHousekeeping()
    #expect(await harness.transport.stored.isEmpty)
  }

  @Test("Ended-record cleanup respects cooldown per account generation while still retrying pending work")
  func cleanupCooldownAndPendingRetry() async throws {
    let harness = StoryHarness(awaitHousekeeping: false, endedRecordCleanupCooldown: 300)
    try await harness.service.refresh()
    await harness.service.waitForHousekeeping()
    #expect(await harness.transport.count(.listCircles) == 1)

    let pendingStory = StoryFixtures.story("3pending")
    harness.store.setPending(.end, story: pendingStory.id, space: pendingStory.circle.uri.uriString())
    try await harness.service.refresh()
    await harness.service.waitForHousekeeping()
    #expect(await harness.transport.count(.listCircles) == 1)
    #expect(await harness.transport.count(.end) == 1)
    #expect(harness.store.pending.isEmpty)

    // Each refresh takes the server's time again, so the server's has to move too.
    harness.time.advance(301)
    await harness.transport.setServerTime(StoryFixtures.serverStart.addingTimeInterval(301))
    try await harness.service.refresh()
    await harness.service.waitForHousekeeping()
    #expect(await harness.transport.count(.listCircles) == 2)

    harness.switchAccount()
    try await harness.service.refresh()
    await harness.service.waitForHousekeeping()
    #expect(await harness.transport.count(.listCircles) == 3)
  }

  @Test("Overlapping ended-record cleanup requests deduplicate into a single pass")
  func deleteEndedRecordsSingleFlight() async throws {
    let harness = StoryHarness(awaitHousekeeping: false)
    try await harness.service.refresh(housekeeping: false)
    await harness.transport.hold(.listCircles)

    let first = Task { await harness.service.runHousekeeping() }
    for _ in 0..<200 {
      if await harness.transport.isHolding(.listCircles) { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(await harness.transport.isHolding(.listCircles))
    let second = Task { await harness.service.runHousekeeping() }
    try await Task.sleep(for: .milliseconds(25))
    await harness.transport.release(.listCircles)
    await first.value
    await second.value
    #expect(await harness.transport.count(.listCircles) == 1)
  }

  @Test("Ended-record cleanup bounds Circle concurrency and batches deletes per Circle")
  func deleteEndedRecordsBoundedConcurrencyAndBatching() async throws {
    let harness = StoryHarness(awaitHousekeeping: false)
    var circles: [CircleSummary] = []
    for index in 0..<6 {
      let space = try SpaceRef(uriString: "at:space/\(StoryFixtures.alice)/blue.catbird.circle.encrypted/3c\(index)")
      circles.append(StoryFixtures.summary(space, name: "Circle \(index)"))
      let ended1 = try CircleStoryRecord.storyURI(authorDID: StoryFixtures.alice, rkey: "3old\(index)a")
      let ended2 = try CircleStoryRecord.storyURI(authorDID: StoryFixtures.alice, rkey: "3old\(index)b")
      let running = try CircleStoryRecord.storyURI(authorDID: StoryFixtures.alice, rkey: "3new\(index)")
      await harness.transport.setStored(
        [
          .init(story: ended1, endsAt: StoryFixtures.serverStart.addingTimeInterval(-10)),
          .init(story: ended2, endsAt: StoryFixtures.serverStart.addingTimeInterval(-1)),
          .init(story: running, endsAt: StoryFixtures.serverStart.addingTimeInterval(60))
        ],
        for: space)
    }
    await harness.transport.setCircles(circles)
    await harness.transport.setRecordsDelay(.milliseconds(30))

    try await harness.service.refresh()
    await harness.service.waitForHousekeeping()

    #expect(await harness.transport.maxInFlightRecords <= 4)
    #expect(await harness.transport.count(.records) == 6)
    let batches = await harness.transport.deleteBatches
    #expect(batches.count == 6)
    #expect(batches.allSatisfy { $0.count == 2 })
    for circle in circles {
      let remaining = await harness.transport.storedBySpace[circle.uri.uriString()] ?? []
      #expect(remaining.count == 1)
    }
  }

  @Test("A Circle that fails ended-record cleanup does not cancel the remaining Circles")
  func deleteEndedRecordsContinuesWhenOneCircleFails() async throws {
    let harness = StoryHarness(awaitHousekeeping: false)
    var circles: [CircleSummary] = []
    for index in 0..<3 {
      let space = try SpaceRef(uriString: "at:space/\(StoryFixtures.alice)/blue.catbird.circle.encrypted/3f\(index)")
      circles.append(StoryFixtures.summary(space, name: "Circle \(index)"))
      let ended = try CircleStoryRecord.storyURI(authorDID: StoryFixtures.alice, rkey: "3old\(index)")
      let running = try CircleStoryRecord.storyURI(authorDID: StoryFixtures.alice, rkey: "3new\(index)")
      await harness.transport.setStored(
        [
          .init(story: ended, endsAt: StoryFixtures.serverStart.addingTimeInterval(-10)),
          .init(story: running, endsAt: StoryFixtures.serverStart.addingTimeInterval(60))
        ],
        for: space)
    }
    await harness.transport.setCircles(circles)
    await harness.transport.fail(.records, URLError(.timedOut))

    try await harness.service.refresh()
    await harness.service.waitForHousekeeping()

    #expect(await harness.transport.count(.records) == 3)
    #expect(await harness.transport.deleteBatches.count == 2)
    var cleanedCount = 0
    for circle in circles {
      let remaining = await harness.transport.storedBySpace[circle.uri.uriString()] ?? []
      if remaining.count == 1 { cleanedCount += 1 }
    }
    #expect(cleanedCount == 2)
  }
}

@Suite("Circle story batch deletes")
struct CircleStoryBatchDeleteTests {
  private func transport(_ raw: CapturingRawXRPC) async -> GatewayCircleTransport {
    let client = await ATProtoClient(baseURL: URL(string: "http://127.0.0.1:9")!)
    return GatewayCircleTransport(client: client, repoDID: { StoryFixtures.alice }, rawXRPC: raw)
  }

  @Test("Batched story deletes send multiple delete entries in one applyWrites call")
  func batchedDeleteRecords() async throws {
    let raw = CapturingRawXRPC()
    let stories = try ["3a", "3b", "3c"].map {
      try CircleStoryRecord.storyURI(authorDID: StoryFixtures.alice, rkey: $0)
    }
    try await (await transport(raw)).deleteStoryRecords(space: StoryFixtures.space, stories: stories)
    let calls = await raw.calls
    #expect(calls.count == 1)
    let call = try #require(calls.first)
    #expect(call.nsid == "com.atproto.space.applyWrites")
    let body = try #require(try JSONSerialization.jsonObject(with: call.body) as? [String: Any])
    #expect(body["space"] as? String == StoryFixtures.space.uriString())
    #expect(body["repo"] as? String == StoryFixtures.alice)
    let writes = try #require(body["writes"] as? [[String: Any]])
    #expect(writes.count == 3)
    #expect(
      writes.compactMap { $0["$type"] as? String }
        == Array(repeating: "com.atproto.space.applyWrites#delete", count: 3))
    #expect(
      writes.compactMap { $0["collection"] as? String }
        == Array(repeating: CircleStoryRecord.collection, count: 3))
    #expect(writes.compactMap { $0["rkey"] as? String } == ["3a", "3b", "3c"])
  }

  @Test("Batched story deletes chunk large lists to stay within write limits")
  func batchedDeleteChunking() async throws {
    let raw = CapturingRawXRPC()
    let total = GatewayCircleTransport.maxStoryDeleteBatchSize + 5
    let stories = try (0..<total).map { index in
      try CircleStoryRecord.storyURI(authorDID: StoryFixtures.alice, rkey: "3k\(index)")
    }
    try await (await transport(raw)).deleteStoryRecords(space: StoryFixtures.space, stories: stories)
    let calls = await raw.calls
    #expect(calls.count == 2)
    let counts = try calls.map { call -> Int in
      let body = try #require(try JSONSerialization.jsonObject(with: call.body) as? [String: Any])
      let writes = try #require(body["writes"] as? [[String: Any]])
      return writes.count
    }
    #expect(counts == [GatewayCircleTransport.maxStoryDeleteBatchSize, 5])
  }

  @Test("Batched story deletes ignore empty input and reject foreign repos before sending")
  func batchedDeleteEmptyAndWrongRepo() async throws {
    let raw = CapturingRawXRPC()
    let gateway = await transport(raw)
    try await gateway.deleteStoryRecords(space: StoryFixtures.space, stories: [])
    #expect(await raw.calls.isEmpty)

    let own = try CircleStoryRecord.storyURI(authorDID: StoryFixtures.alice, rkey: "3a")
    let foreign = try CircleStoryRecord.storyURI(authorDID: StoryFixtures.bob, rkey: "3b")
    await #expect(throws: CircleStoryError.notOwner) {
      try await gateway.deleteStoryRecords(space: StoryFixtures.space, stories: [own, foreign])
    }
    #expect(await raw.calls.isEmpty)
  }
}
