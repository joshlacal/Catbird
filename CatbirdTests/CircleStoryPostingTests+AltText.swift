import Foundation
import Petrel
import Testing

@testable import Catbird

extension CircleStoryPostingTests {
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
