import Foundation
import SwiftUI

// MARK: - ChatTranscriptLoadState

/// Typed transcript load lifecycle shared across Bluesky and MLS chat data sources.
enum ChatTranscriptLoadState: Equatable, Sendable {
  case idle
  case loading
  case loaded
  case interrupted
  case failed(message: String)
}

// MARK: - ChatActionStatus

enum ChatActionStatusTone: Equatable, Sendable {
  case success
  case failure
}

/// Identifiable transient feedback for message actions (reactions, edits, unsends, deletes).
struct ChatActionStatus: Identifiable, Equatable, Sendable {
  let id: UUID
  let message: String
  let tone: ChatActionStatusTone

  init(id: UUID = UUID(), message: String, tone: ChatActionStatusTone) {
    self.id = id
    self.message = message
    self.tone = tone
  }

  var systemImage: String {
    switch tone {
    case .success:
      "checkmark.circle.fill"
    case .failure:
      "exclamationmark.triangle.fill"
    }
  }
}

// MARK: - UnifiedChatDataSource

/// Protocol for chat data sources (Bluesky and MLS)
@MainActor
protocol UnifiedChatDataSource: Observable, AnyObject {
  associatedtype Message: UnifiedChatMessage

  var messages: [Message] { get }
  var draftText: String { get set }
  var isLoading: Bool { get }
  var error: Error? { get }
  var hasMoreMessages: Bool { get }
  var showsTypingIndicator: Bool { get }
  var typingParticipantAvatarURL: URL? { get }
  var scrollToBottomTrigger: Int { get }
  /// True for chats with more than one other person. Only group chats label
  /// message runs with the sender's name and avatar.
  var isGroupConversation: Bool { get }
  /// Whether failed outgoing messages may offer a Retry action.
  /// False when the local account is no longer a member (removed, left, or closed).
  var canRetryFailedSends: Bool { get }
  /// Whether copied message text should use the sensitive, expiring clipboard.
  var copiesMessageTextAsSensitive: Bool { get }

  func message(for id: String) -> Message?
  func loadMessages() async
  func loadMoreMessages() async
  func sendMessage(text: String) async
  func toggleReaction(messageID: String, emoji: String)
  func addReaction(messageID: String, emoji: String)
  #if os(macOS)
    // The Mac list owns message actions and status banners. UIKit routes them
    // through the conversation controller for the active transport.
    var actionStatus: ChatActionStatus? { get }
    func dismissActionStatus()
    func deleteMessage(messageID: String) async
    /// Removes a message for the current account only.
    func deleteMessageForMe(messageID: String) async
  #endif
  /// Retry a previously failed outgoing send (WS-6.5). Data sources without
  /// pending-send support treat this as a no-op.
  func retryFailedSend(pendingID: String) async
  /// Pre-warms single-use outgoing send credentials when the thread appears or
  /// composer gains focus (WP-4). No-op for transports that do not use per-send tokens.
  func warmSendServiceAuthIfNeeded()
  /// The transcript's read gate (`ChatReadGate`) reports whether arrivals may be
  /// marked read as they land: true while the transcript is on screen, settled at
  /// the bottom and its scene is active.
  func setTranscriptReadEligible(_ eligible: Bool)
  /// Marks the conversation read through everything loaded. Called by the
  /// transcript's read gate on one of its four triggers.
  func markTranscriptRead() async
}

extension UnifiedChatDataSource {
  func setTranscriptReadEligible(_ eligible: Bool) {}
  func markTranscriptRead() async {}
  var showsTypingIndicator: Bool { false }
  var typingParticipantAvatarURL: URL? { nil }
  var scrollToBottomTrigger: Int { 0 }
  var canRetryFailedSends: Bool { true }
  var copiesMessageTextAsSensitive: Bool { false }
  func retryFailedSend(pendingID: String) async {}

  #if os(iOS)
    /// Bind the retry button to its original conversation even if the screen is replaced.
    var retryMessageHandler: (String) -> Void {
      { [weak self] pendingID in
        Task { @MainActor [weak self] in
          guard let self, self.canRetryFailedSends else { return }
          await self.retryFailedSend(pendingID: pendingID)
        }
      }
    }
  #endif

  func warmSendServiceAuthIfNeeded() {}
  #if os(macOS)
    func deleteMessageForMe(messageID: String) async {
      await deleteMessage(messageID: messageID)
    }
  #endif
}

// MARK: - UnifiedChatDataSourceEvent

enum UnifiedChatDataSourceEvent<Message: UnifiedChatMessage>: Sendable {
  case appended(Message)
  case updated(Message)
  case removed(messageID: String)
  case reactionSummaryChanged(messageID: String, summaries: [UnifiedReactionSummary])
  case typingStatusChanged(participantID: String, isTyping: Bool)
}
