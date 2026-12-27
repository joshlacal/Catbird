import CatbirdMLSCore
import Foundation
import Petrel
import PetrelCatbird
import Testing

@testable import Catbird

extension CircleStoryViewerTests {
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

  @MainActor final class ReplyProbe {
    private(set) var recipients: [String] = []
    private var gate: CheckedContinuation<CircleStoryReplyDelivery, any Error>?
    private(set) var reported: [String] = []

    var sender: CircleStoryReplySender {
      { recipientDID, _ in
        self.recipients.append(recipientDID)
        return try await withCheckedThrowingContinuation { self.gate = $0 }
      }
    }

    func report(_ message: String) { reported.append(message) }

    func fail() async throws {
      while gate == nil { try await Task.sleep(for: .milliseconds(2)) }
      gate?.resume(throwing: URLError(.timedOut))
      gate = nil
    }
  }

  private func replyStories() throws -> (first: CircleStory, second: CircleStory) {
    // The listing's author differs from the Circle's owner, who must get the reply.
    let ownerCircle = CircleSummary(
      uri: StoryFixtures.space, circleId: try TID(tidString: "3l7familycirc"), name: "Close",
      owner: try DID(didString: StoryFixtures.bob), memberCount: 2, muted: false)
    return (StoryFixtures.story("3a", circle: ownerCircle), StoryFixtures.story("3b", circle: StoryFixtures.other))
  }

  @Test("A failed reply after the story changes stays with its own story and is reported")
  func failedReplyAfterStoryChange() async throws {
    let (first, second) = try replyStories()
    let probe = ReplyProbe()
    let replies = CircleStoryReplyModel(reportUnseenFailure: probe.report)

    replies.appeared(storyID: first.id)
    replies.setDraft("Love this photo!", for: first.id)
    #expect(replies.holdsPlayback(first.id))
    replies.sendTextReply(for: first, serverNow: StoryFixtures.serverStart, sender: probe.sender)
    #expect(replies.isSending(first.id))
    #expect(replies.draft(for: first.id).isEmpty)
    #expect(replies.holdsPlayback(first.id))

    // Viewer moves on to the next story while the first reply is still in flight.
    replies.disappeared(storyID: first.id)
    replies.appeared(storyID: second.id)
    #expect(!replies.isSending(second.id))
    #expect(!replies.holdsPlayback(second.id))

    try await probe.fail()
    await replies.settle(storyID: first.id)

    #expect(probe.recipients == [StoryFixtures.bob])
    #expect(replies.draft(for: second.id).isEmpty)
    #expect(replies.errorNotice(for: second.id) == nil)
    #expect(!replies.holdsPlayback(second.id))
    #expect(replies.missedNotice?.contains("Close") == true)
    #expect(probe.reported.isEmpty)
    #expect(replies.draft(for: first.id) == "Love this photo!")
    #expect(replies.errorNotice(for: first.id) != nil)

    // Going back shows the draft and its error on the story it belongs to.
    replies.disappeared(storyID: second.id)
    replies.appeared(storyID: first.id)
    #expect(replies.missedNotice == nil)
    #expect(replies.holdsPlayback(first.id))
  }

  @Test("Leaving the viewer mid-send cannot send twice, and a failure is still reported")
  func replyOutlivesViewer() async throws {
    let (first, _) = try replyStories()
    let probe = ReplyProbe()
    let replies = CircleStoryReplyModel(reportUnseenFailure: probe.report)

    replies.appeared(storyID: first.id)
    replies.setDraft("Still here?", for: first.id)
    replies.sendTextReply(for: first, serverNow: StoryFixtures.serverStart, sender: probe.sender)
    replies.disappeared(storyID: first.id)

    // Reopening the story while the send is in flight does not start another one.
    replies.appeared(storyID: first.id)
    #expect(replies.isSending(first.id))
    replies.setDraft("Again", for: first.id)
    replies.sendTextReply(for: first, serverNow: StoryFixtures.serverStart, sender: probe.sender)
    replies.sendReaction("🔥", for: first, serverNow: StoryFixtures.serverStart, sender: probe.sender)
    replies.setDraft("", for: first.id)
    replies.disappeared(storyID: first.id)

    try await probe.fail()
    await replies.settle(storyID: first.id)

    #expect(probe.recipients == [StoryFixtures.bob])
    #expect(probe.reported.count == 1)
    #expect(replies.draft(for: first.id) == "Still here?")
    #expect(!replies.isSending(first.id))
  }

  @Test("A failed reply on the same story restores the draft and holds playback until dismissed")
  func failedReplyRestoresDraftOnSameStory() async {
    let first = StoryFixtures.story("3a")
    let replies = CircleStoryReplyModel()
    replies.appeared(storyID: first.id)
    replies.setDraft("Still here", for: first.id)

    replies.sendTextReply(
      for: first,
      serverNow: StoryFixtures.serverStart,
      sender: { _, _ in throw URLError(.notConnectedToInternet) }
    )
    await replies.settle(storyID: first.id)

    #expect(!replies.isSending(first.id))
    #expect(replies.draft(for: first.id) == "Still here")
    #expect(replies.errorNotice(for: first.id) != nil)
    #expect(replies.missedNotice == nil)
    #expect(replies.holdsPlayback(first.id))

    replies.setDraft("", for: first.id)
    #expect(replies.holdsPlayback(first.id))
    replies.dismissError(for: first.id)
    #expect(!replies.holdsPlayback(first.id))
  }

  @Test("A cancelled reply is not reported as sent")
  func cancelledReplyKeepsDraft() async {
    let first = StoryFixtures.story("3a")
    let replies = CircleStoryReplyModel()
    replies.appeared(storyID: first.id)
    replies.setDraft("Still here", for: first.id)

    replies.sendTextReply(
      for: first, serverNow: StoryFixtures.serverStart, sender: { _, _ in throw CancellationError() })
    await replies.settle(storyID: first.id)

    #expect(replies.confirmation(for: first.id) == nil)
    #expect(replies.draft(for: first.id) == "Still here")
    #expect(replies.errorNotice(for: first.id) != nil)
  }
}
