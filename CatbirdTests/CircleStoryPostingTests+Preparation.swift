import Foundation
import Petrel
import Testing

@testable import Catbird

extension CircleStoryPostingTests {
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
}
