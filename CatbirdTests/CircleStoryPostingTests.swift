import CatbirdMLSCore
import Foundation
import Petrel
import PetrelCatbird
import Synchronization
import Testing

@testable import Catbird

@Suite("Circle story posting")
struct CircleStoryPostingTests {
  private let firstStory = "at://did:plc:alice/blue.catbird.circle.story/3kstory1"

  @Test("Uploads ciphertext, sends the half, then writes the record with sealed verbatim")
  func order() async throws {
    let harness = StoryHarness()
    let result = try await harness.post()

    #expect(result == .posted(try ATProtocolURI(uriString: firstStory)))
    let calls = await harness.transport.calls
    #expect(calls.count == 4)
    #expect(Set(calls.prefix(2)) == ["list", "upload"])
    #expect(Array(calls.dropFirst(2)) == ["put", "publish"])
    let upload = try #require(await harness.transport.uploads.first)
    #expect(upload != StoryFixtures.jpeg)
    let record = try #require(await harness.transport.records[firstStory])
    #expect(RawJSON.memberString("sealed", in: Data(record.utf8)) == StoryFixtures.sealedJSON)
    let put = try #require(await harness.transport.puts.first)
    #expect(record.contains("\"createdAt\":\"\(put.createdAt)\""))
    #expect(record.contains("\"expiresAt\":\"\(put.expiresAt)\""))
    #expect(harness.store.pending.isEmpty)
  }

  @Test("Times come from the server, whatever the device clock says")
  func serverTime() async throws {
    let harness = StoryHarness()
    _ = try await harness.post()
    let draft = try #require(await harness.crypto.drafts.first)
    #expect(draft.createdAt == StoryFixtures.serverStart)
    #expect(draft.now == StoryFixtures.serverStart)
    #expect(draft.expiresAt == StoryFixtures.serverStart.addingTimeInterval(86_400))
    #expect(draft.spaceURI == StoryFixtures.space.uriString())
    #expect(draft.serverMemberDIDs == [StoryFixtures.bob])
    #expect(draft.serverHighestKeyVersion == 4)
  }

  @Test("Leaving members out is asked before the half or the record are sent")
  func exclusions() async throws {
    let harness = StoryHarness()
    await harness.crypto.setExcluded([(StoryFixtures.bob, "no keys")], unreachable: [StoryFixtures.bob])
    let result = try await harness.post { exclusions in
      #expect(exclusions.excluded == [.init(did: StoryFixtures.bob, unreachable: true)])
      return false
    }
    #expect(result == .cancelled)
    let calls = await harness.transport.calls
    #expect(calls.count == 2)
    #expect(Set(calls) == ["list", "upload"])
  }

  @Test("Stories switched off posts nothing")
  func switchedOff() async throws {
    let harness = StoryHarness(supportsStories: false)
    await #expect(throws: CircleStoryError.unavailable) { try await harness.post() }
    #expect(await harness.transport.calls.isEmpty)
  }

  @Test("A failed upload or seal sends neither half nor record")
  func preparationFailures() async throws {
    let harness = StoryHarness()
    await harness.transport.fail(.upload, URLError(.notConnectedToInternet))
    await #expect(throws: CircleStoryError.network) { try await harness.post() }

    await harness.crypto.setSealError(CircleCryptoError.needsConfirmation(.noList))
    await #expect(throws: CircleError.memberListNeedsConfirmation) { try await harness.post() }
    #expect(await harness.transport.count(.put) == 0)
    #expect(await harness.transport.count(.publish) == 0)
  }

  @Test("A lost answer for the half repeats the same request and never ends first")
  func lostPutAnswer() async throws {
    let harness = StoryHarness()
    await harness.transport.fail(.put, CircleStoryWriteError.unknown)
    _ = try await harness.post()
    let calls = await harness.transport.calls
    #expect(calls.count == 5)
    #expect(Set(calls.prefix(2)) == ["list", "upload"])
    #expect(Array(calls.dropFirst(2)) == ["put", "put", "publish"])
    let puts = await harness.transport.puts
    #expect(puts[0].story == puts[1].story)
    #expect(puts[0].serviceHalf == puts[1].serviceHalf)
  }

  @Test("A half that stays unanswered is ended and nothing is written")
  func putNeverAnswers() async throws {
    let harness = StoryHarness()
    await harness.transport.fail(
      .put, CircleStoryWriteError.unknown, CircleStoryWriteError.unknown, CircleStoryWriteError.unknown)
    await #expect(throws: CircleStoryError.network) { try await harness.post() }
    let calls = await harness.transport.calls
    #expect(calls.count == 6)
    #expect(Set(calls.prefix(2)) == ["list", "upload"])
    #expect(Array(calls.dropFirst(2)) == ["put", "put", "put", "end"])
    #expect(harness.store.pending.isEmpty)
  }

  @Test("A refused half is not retried")
  func putRefused() async throws {
    let harness = StoryHarness()
    await harness.transport.fail(.put, CircleStoryWriteError.rejected)
    await #expect(throws: CircleStoryError.postFailed) { try await harness.post() }
    let calls = await harness.transport.calls
    #expect(calls.count == 3)
    #expect(Set(calls.prefix(2)) == ["list", "upload"])
    #expect(Array(calls.dropFirst(2)) == ["put"])
    #expect(harness.store.pending.isEmpty)
  }

  @Test("A refused write ends the story")
  func writeRefused() async throws {
    let harness = StoryHarness()
    await harness.transport.fail(.publish, CircleStoryWriteError.rejected)
    await #expect(throws: CircleStoryError.postFailed) { try await harness.post() }
    let calls = await harness.transport.calls
    #expect(calls.count == 6)
    #expect(Set(calls.prefix(2)) == ["list", "upload"])
    #expect(Array(calls.dropFirst(2)) == ["put", "publish", "exists", "end"])
    #expect(harness.store.pending.isEmpty)
  }

  @Test("An unknown write that landed is a success")
  func unknownWriteFound() async throws {
    let harness = StoryHarness()
    await harness.transport.setPublishLandsAnyway()
    await harness.transport.fail(.publish, CircleStoryWriteError.unknown)
    let result = try await harness.post()
    #expect(result == .posted(try ATProtocolURI(uriString: firstStory)))
    #expect(await harness.transport.count(.end) == 0)
  }

  @Test("An unknown write that did not land ends the story")
  func unknownWriteMissing() async throws {
    let harness = StoryHarness()
    await harness.transport.fail(.publish, CircleStoryWriteError.unknown)
    await #expect(throws: CircleStoryError.postFailed) { try await harness.post() }
    #expect(await harness.transport.count(.end) == 1)
  }

  @Test("When the lookup fails too, nothing is ended until it answers")
  func unknownWriteUnresolved() async throws {
    let harness = StoryHarness()
    await harness.transport.setPublishLandsAnyway()
    await harness.transport.fail(.publish, CircleStoryWriteError.unknown)
    let down = URLError(.timedOut)
    await harness.transport.fail(.exists, down, down, down)
    await #expect(throws: CircleStoryError.postUnconfirmed) { try await harness.post() }
    #expect(await harness.transport.count(.end) == 0)

    try await harness.service.refresh()
    #expect(await harness.transport.count(.end) == 0)
    #expect(harness.store.pending.isEmpty)
  }

  @Test("A failed cleanup is kept and retried on the next refresh")
  func failedEndRetried() async throws {
    let harness = StoryHarness()
    await harness.transport.fail(.publish, CircleStoryWriteError.rejected)
    await harness.transport.fail(.end, URLError(.timedOut))
    await #expect(throws: CircleStoryError.postFailed) { try await harness.post() }
    try await harness.service.refresh()
    #expect(await harness.transport.count(.end) == 2)
    #expect(harness.store.pending.isEmpty)
  }

  @Test("A retry uses a new address and seals again")
  func retryUsesNewAddress() async throws {
    let harness = StoryHarness()
    await harness.transport.fail(.publish, CircleStoryWriteError.rejected)
    await #expect(throws: CircleStoryError.postFailed) { try await harness.post() }
    _ = try await harness.post()
    let drafts = await harness.crypto.drafts
    #expect(drafts.map(\.storyURI) == [firstStory, "at://did:plc:alice/blue.catbird.circle.story/3kstory2"])
  }

  @Test("An account switch mid-flight stops before the next request", arguments: ["list", "upload", "put"])
  func accountSwitch(after step: String) async throws {
    let harness = StoryHarness()
    let call = try #require(StoryTransport.Call(rawValue: step))
    await harness.transport.on(call) { harness.switchAccount() }
    await #expect(throws: CancellationError.self) { try await harness.post() }
    let calls = await harness.transport.calls
    #expect(calls.contains(step))
    if step == "put" {
      #expect(calls.last == "put")
    } else {
      #expect(await harness.transport.count(.put) == 0)
    }
    #expect(await harness.transport.count(.publish) == 0)
  }

  @Test("A second tap while posting does nothing")
  @MainActor
  func secondTap() async throws {
    let harness = StoryHarness()
    let model = CircleStoryPostingModel(service: harness.service)
    model.post(jpeg: StoryFixtures.jpeg, width: 4, height: 8, to: StoryFixtures.circle)
    model.post(jpeg: StoryFixtures.jpeg, width: 4, height: 8, to: StoryFixtures.circle)
    await model.settle()
    #expect(model.state == .posted)
    #expect(await harness.transport.count(.publish) == 1)
  }

  @Test("The model waits for the owner before leaving someone out")
  @MainActor
  func confirmation() async throws {
    let harness = StoryHarness()
    await harness.crypto.setExcluded([(StoryFixtures.bob, "no keys")], unreachable: [])
    let model = CircleStoryPostingModel(service: harness.service)
    model.post(jpeg: StoryFixtures.jpeg, width: 4, height: 8, to: StoryFixtures.circle)
    while case .posting = model.state { try await Task.sleep(for: .milliseconds(2)) }
    guard case .confirming = model.state else {
      Issue.record("expected a confirmation, got \(model.state)")
      return
    }
    #expect(await harness.transport.count(.put) == 0)
    model.resolve(postWithoutThem: true)
    await model.settle()
    #expect(model.state == .posted)
  }

  @Test("Preparation overlaps server-time lookup, picture upload, and audience resolution")
  func concurrentPreparationOverlap() async throws {
    let audienceStarted = Mutex(false)
    let harness = StoryHarness(audience: { _ in
      audienceStarted.withLock { $0 = true }
      return CircleStoryAudience(memberDIDs: [StoryFixtures.bob], highestKeyVersion: 4)
    })
    await harness.transport.hold(.list)
    let postTask = Task { try await harness.post() }
    for _ in 0..<200 {
      if await harness.transport.isHolding(.list),
        await harness.transport.count(.upload) == 1,
        audienceStarted.withLock({ $0 })
      {
        break
      }
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(await harness.transport.isHolding(.list))
    #expect(await harness.transport.count(.upload) == 1)
    #expect(audienceStarted.withLock { $0 })
    await harness.transport.release(.list)
    let result = try await postTask.value
    #expect(result == .posted(try ATProtocolURI(uriString: firstStory)))
  }

  @Test("Preparation failure cancels sibling tasks immediately")
  func preparationCancelsSiblingsOnFailure() async throws {
    let harness = StoryHarness()
    await harness.transport.hold(.list)
    await harness.transport.fail(.upload, URLError(.notConnectedToInternet))
    await #expect(throws: CircleStoryError.network) { try await harness.post() }
    #expect(await harness.transport.cancelledHeldCalls.contains(.list))
    #expect(await harness.transport.count(.put) == 0)
    #expect(await harness.transport.count(.publish) == 0)
  }

  @Test("Server clock syncs as soon as listStories returns, even if upload is slow")
  func slowUploadSyncsClockImmediately() async throws {
    let harness = StoryHarness()
    await harness.transport.hold(.upload)
    let postTask = Task { try await harness.post() }
    for _ in 0..<200 {
      if await harness.transport.isHolding(.upload), harness.service.serverNow() != nil { break }
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(await harness.transport.isHolding(.upload))
    #expect(harness.service.serverNow() == StoryFixtures.serverStart)
    harness.time.advance(15)
    await harness.transport.release(.upload)
    _ = try await postTask.value
    let draft = try #require(await harness.crypto.drafts.first)
    let expected = StoryFixtures.serverStart.addingTimeInterval(15)
    #expect(draft.createdAt == expected)
    #expect(draft.now == expected)
    #expect(draft.expiresAt == expected.addingTimeInterval(CircleStoryRecord.lifetime))
  }

  @Test("Alt text seals into CircleStoryPictureKey and whitespace normalizes to nil")
  func altTextPropagation() async throws {
    let harness = StoryHarness()
    _ = try await harness.post(alt: "  Trail winding through sunlit pine trees  ")
    _ = try await harness.post(alt: "   \n  ")
    let drafts = await harness.crypto.drafts
    #expect(drafts.count == 2)
    #expect(drafts[0].picture.alt == "Trail winding through sunlit pine trees")
    #expect(drafts[1].picture.alt == nil)
  }

  @Test("Posting model forwards alt text into the sealed story draft")
  @MainActor
  func postingModelAltText() async throws {
    let harness = StoryHarness()
    let model = CircleStoryPostingModel(service: harness.service)
    model.post(
      jpeg: StoryFixtures.jpeg, width: 4, height: 8,
      alt: "Mountain ridge at sunrise", to: StoryFixtures.circle)
    await model.settle()
    #expect(model.state == .posted)
    let draft = try #require(await harness.crypto.drafts.first)
    #expect(draft.picture.alt == "Mountain ridge at sunrise")
  }

  @Test("Retrying an unconfirmed post reports when only the alt text changed")
  @MainActor
  func unconfirmedRetryDetectsAltTextChange() async throws {
    let harness = StoryHarness()
    await harness.transport.setPublishLandsAnyway()
    await harness.transport.fail(.publish, CircleStoryWriteError.unknown)
    let down = URLError(.timedOut)
    await harness.transport.fail(.exists, down, down, down)

    let model = CircleStoryPostingModel(service: harness.service)
    model.post(
      jpeg: StoryFixtures.jpeg, width: 4, height: 8,
      alt: "Original description", to: StoryFixtures.circle)
    await model.settle()
    guard case .failed = model.state else {
      Issue.record("expected unconfirmed failure, got \(model.state)")
      return
    }
    #expect(!model.canRetry)

    // Retry with the exact same JPEG but updated alt text: must not treat the earlier post as this edit.
    model.post(
      jpeg: StoryFixtures.jpeg, width: 4, height: 8,
      alt: "Updated description", to: StoryFixtures.circle)
    await model.settle()
    guard case .failed = model.state else {
      Issue.record("expected earlier-posted notice for alt-text edit, got \(model.state)")
      return
    }
    #expect(model.canRetry)
  }
}

@Suite("Circle story transport")
struct CircleStoryTransportTests {
  private func transport(_ raw: CapturingRawXRPC) async -> GatewayCircleTransport {
    let client = await ATProtoClient(baseURL: URL(string: "http://127.0.0.1:9")!)
    return GatewayCircleTransport(client: client, repoDID: { StoryFixtures.alice }, rawXRPC: raw)
  }

  @Test("The half goes out with the signed time strings and bytes")
  func putBody() async throws {
    let raw = CapturingRawXRPC()
    try await (await transport(raw)).putStoryHalf(
      CircleStoryHalfUpload(
        space: StoryFixtures.space, story: StoryFixtures.story("3a").uri,
        createdAt: "2027-01-01T00:00:00.000Z", expiresAt: "2027-01-02T00:00:00.000Z",
        authorEpochHead: Data([1]), serviceHalfCommitment: Data([2]), serviceHalf: Data([3])))
    let call = try #require(await raw.calls.first)
    #expect(call.nsid == "blue.catbird.circle.putStoryHalf")
    let body = try #require(try JSONSerialization.jsonObject(with: call.body) as? [String: Any])
    #expect(body["createdAt"] as? String == "2027-01-01T00:00:00.000Z")
    #expect((body["serviceHalf"] as? [String: String])?["$bytes"] == "Aw==")
  }

  @Test("The record reaches the server byte for byte")
  func recordBytes() async throws {
    let raw = CapturingRawXRPC()
    await raw.setResponse(
      Data(
        #"{"results":[{"$type":"com.atproto.space.applyWrites#createResult","uri":"at://did:plc:alice/blue.catbird.circle.story/3a","cid":"bafkreiem4twkqzsq2aj4shbycd4yvoj2cx72vezicletlhi7dijjciqpui"}]}"#
          .utf8))
    let blob = Blob(
      ref: ATProtoLink(cid: try CID.parse(StoryFixtures.cid)), mimeType: "application/octet-stream", size: 3)
    let record = try CircleStoryRecord.json(
      circleID: "3l7familycirc", createdAt: "2027-01-01T00:00:00.000Z", expiresAt: "2027-01-02T00:00:00.000Z",
      sealedJSON: StoryFixtures.sealedJSON, picture: blob)
    try await (await transport(raw)).publishStoryRecord(
      space: StoryFixtures.space, story: StoryFixtures.story("3a").uri, recordJSON: record)
    let body = try #require(await raw.calls.first?.body)
    #expect(try #require(String(bytes: body, encoding: .utf8)).contains(record))
    #expect(record.contains(StoryFixtures.sealedJSON))
  }

  @Test("Nothing is written for another account's address")
  func wrongRepo() async throws {
    let raw = CapturingRawXRPC()
    let story = try CircleStoryRecord.storyURI(authorDID: StoryFixtures.bob, rkey: "3a")
    await #expect(throws: CircleStoryWriteError.rejected) {
      try await (await transport(raw)).publishStoryRecord(space: StoryFixtures.space, story: story, recordJSON: "{}")
    }
    await #expect(throws: CircleStoryError.notOwner) {
      try await (await transport(raw)).endStory(space: StoryFixtures.space, story: story)
    }
    #expect(await raw.calls.isEmpty)
  }

  @Test("Only a client refusal counts as certainly not written")
  func writeErrors() {
    func status(_ code: Int) -> CircleStoryWriteError {
      GatewayCircleTransport.writeError(ATProtoXRPCError(error: "x", message: nil, statusCode: code))
    }
    #expect(status(400) == .rejected)
    #expect(status(429) == .rejected)
    #expect(status(408) == .unknown)
    #expect(status(502) == .unknown)
    #expect(GatewayCircleTransport.writeError(URLError(.timedOut)) == .unknown)
  }
}
