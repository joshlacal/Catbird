import Foundation
import OSLog
import Observation
import SwiftUI

private let storyReplyLogger = Logger(subsystem: "blue.catbird", category: "CircleStoryReply")

/// Result of attempting to send an encrypted 1:1 story reply or reaction.
struct CircleStoryReplyDelivery: Sendable, Equatable {
  let delivered: Bool
  let notice: String?
}

/// Applies a confirmation change with the given motion.
typealias CircleStoryReplyAnimator = @MainActor (MotionIntent, @escaping () -> Void) -> Void

/// Dispatches an encrypted 1:1 story reply or reaction to a verified recipient DID.
typealias CircleStoryReplySender =
  @MainActor @Sendable (
    _ recipientDID: String, _ text: String
  ) async throws -> CircleStoryReplyDelivery

/// Drafts and private sends for Circle Story replies, one per account.
///
/// It outlives the reply bar and the viewer, and keeps every draft, send and
/// failure under the story it was written for, together with that story's
/// recipient. A send that finishes after the viewer has moved on never touches
/// another story's field, can't be repeated while it is in flight, and is
/// reported if it failed.
@MainActor
@Observable
final class CircleStoryReplyModel {
  private struct Reply {
    var draft = ""
    var isSending = false
    var confirmation: String?
    var errorNotice: String?
  }

  private struct Outgoing {
    let text: String
    let confirmation: String
    /// The draft to put back if it isn't sent.
    let restoreOnFailure: String?
  }

  private var replies: [String: Reply] = [:]
  /// A send that failed for a story other than the one on screen.
  private(set) var missedNotice: String?

  /// The story whose reply bar is on screen now.
  @ObservationIgnored private var visibleStoryID: String?
  @ObservationIgnored private var missedStoryID: String?
  @ObservationIgnored private var sendTasks: [String: Task<Void, Never>] = [:]
  @ObservationIgnored private var confirmationTasks: [String: Task<Void, Never>] = [:]
  /// Reports a failure when no reply bar is on screen to show it.
  @ObservationIgnored private let reportUnseenFailure: @MainActor (String) -> Void

  init(reportUnseenFailure: @escaping @MainActor (String) -> Void = { _ in }) {
    self.reportUnseenFailure = reportUnseenFailure
  }

  func draft(for storyID: String) -> String { replies[storyID]?.draft ?? "" }
  func setDraft(_ draft: String, for storyID: String) { replies[storyID, default: Reply()].draft = draft }
  func isSending(_ storyID: String) -> Bool { replies[storyID]?.isSending ?? false }
  func confirmation(for storyID: String) -> String? { replies[storyID]?.confirmation }
  func errorNotice(for storyID: String) -> String? { replies[storyID]?.errorNotice }

  func hasDraft(for storyID: String) -> Bool {
    !draft(for: storyID).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  /// Keeps the viewer paused while this story has a send in flight, a draft, or a visible error.
  func holdsPlayback(_ storyID: String?) -> Bool {
    guard let storyID else { return false }
    return isSending(storyID) || hasDraft(for: storyID) || errorNotice(for: storyID) != nil
  }

  func appeared(storyID: String) {
    visibleStoryID = storyID
    if missedStoryID == storyID { dismissMissedNotice() }
  }

  func disappeared(storyID: String) {
    if visibleStoryID == storyID { visibleStoryID = nil }
  }

  func dismissError(for storyID: String) { replies[storyID]?.errorNotice = nil }

  func dismissMissedNotice() {
    missedNotice = nil
    missedStoryID = nil
  }

  func sendTextReply(
    for story: CircleStory,
    serverNow: Date?,
    sender: @escaping CircleStoryReplySender,
    onDelivered: @escaping @MainActor () -> Void = {},
    animate: @escaping CircleStoryReplyAnimator = { _, changes in changes() }
  ) {
    let createdAt = CircleStoryRecord.date(story.createdAt)
    let sentText = draft(for: story.id)
    guard
      !isSending(story.id),
      let text = CircleStoryReplyFormatter.replyMessage(
        body: sentText, circleName: story.circle.name, createdAt: createdAt, now: serverNow)
    else { return }
    setDraft("", for: story.id)
    dispatch(
      Outgoing(
        text: text,
        confirmation: String(
          localized: "Sent privately", comment: "Brief confirmation after sending a private story reply."),
        restoreOnFailure: sentText),
      for: story,
      sender: sender,
      onDelivered: onDelivered,
      animate: animate
    )
  }

  func sendReaction(
    _ emoji: String,
    for story: CircleStory,
    serverNow: Date?,
    sender: @escaping CircleStoryReplySender,
    onDelivered: @escaping @MainActor () -> Void = {},
    animate: @escaping CircleStoryReplyAnimator = { _, changes in changes() }
  ) {
    let createdAt = CircleStoryRecord.date(story.createdAt)
    let text = CircleStoryReplyFormatter.reactionMessage(
      emoji: emoji, circleName: story.circle.name, createdAt: createdAt, now: serverNow)
    dispatch(
      Outgoing(
        text: text,
        confirmation: String(
          localized: "Sent \(emoji) privately",
          comment: "Brief confirmation after sending a quick emoji reaction to a story — %@ is the emoji."),
        restoreOnFailure: nil),
      for: story,
      sender: sender,
      onDelivered: onDelivered,
      animate: animate
    )
  }

  // periphery:ignore - for tests: returns once the story's reply send has finished.
  func settle(storyID: String) async {
    await sendTasks[storyID]?.value
  }

  private func dispatch(
    _ outgoing: Outgoing,
    for story: CircleStory,
    sender: @escaping CircleStoryReplySender,
    onDelivered: @escaping @MainActor () -> Void,
    animate: @escaping CircleStoryReplyAnimator
  ) {
    let storyID = story.id
    guard !isSending(storyID) else { return }
    replies[storyID, default: Reply()].isSending = true
    replies[storyID]?.errorNotice = nil
    let recipientDID = story.circle.owner.didString()
    let circleName = story.circle.name
    sendTasks[storyID] = Task { @MainActor [weak self] in
      // Cancellation has no user-facing message, but the reply still was not sent.
      let notSent = String(
        localized: "Your reply wasn’t sent.", comment: "Shown when a private story reply fails without a reason.")
      let failure: String?
      do {
        let delivery = try await sender(recipientDID, outgoing.text)
        failure = delivery.delivered ? nil : delivery.notice ?? notSent
      } catch {
        storyReplyLogger.error("Story private reply failed: \(error.localizedDescription, privacy: .public)")
        failure =
          UserFacingError.message(
            for: error,
            action: String(
              localized: "send your reply", comment: "Action phrase when replying to a Circle Story fails."))
          ?? notSent
      }
      guard let self else { return }
      self.replies[storyID]?.isSending = false
      if let failure {
        self.fail(failure, storyID: storyID, circleName: circleName, restoring: outgoing.restoreOnFailure)
      } else {
        onDelivered()
        self.showConfirmation(outgoing.confirmation, storyID: storyID, animate: animate)
      }
    }
  }

  private func fail(_ notice: String, storyID: String, circleName: String, restoring text: String?) {
    if let text, draft(for: storyID).isEmpty { setDraft(text, for: storyID) }
    replies[storyID, default: Reply()].errorNotice = notice
    guard visibleStoryID != storyID else { return }
    let message = String(
      localized: "Your reply to a story in \(circleName) wasn’t sent. \(notice)",
      comment: "Shown when a private story reply fails after the viewer moved on — Circle name, then the reason.")
    missedNotice = message
    missedStoryID = storyID
    if visibleStoryID == nil { reportUnseenFailure(message) }
  }

  private func showConfirmation(
    _ message: String, storyID: String, animate: @escaping CircleStoryReplyAnimator
  ) {
    confirmationTasks[storyID]?.cancel()
    animate(.enter) { self.replies[storyID, default: Reply()].confirmation = message }
    confirmationTasks[storyID] = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(1800))
      guard let self, !Task.isCancelled else { return }
      animate(.exit) { self.replies[storyID]?.confirmation = nil }
    }
  }
}
