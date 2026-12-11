#if os(iOS)
import OSLog
import UIKit

/// Gives the keyboard the chat's recent messages so Apple Intelligence can
/// suggest replies (Smart Reply). The keyboard ignores the context where Apple
/// Intelligence is off or unavailable, and before iOS 18.4 nothing is attached.
///
/// The context exists only while the chat is on screen: with App Lock on, the
/// locked app shows no chat at all, so no composer can hand text to the keyboard.
@MainActor
final class ChatSmartReplyCoordinator {
  private static let logger = Logger(subsystem: "blue.catbird", category: "ChatSmartReply")

  /// The chat the keyboard may read, or nil when it may read none.
  private var conversation: ChatSmartReplyConversation?
  private weak var attachedTextView: UITextView?
  private var attachedSnapshot: ChatSmartReplySnapshot?

  /// Records which chat the keyboard may read and which text view it types
  /// into. Returns true when the context has to be rebuilt with
  /// `refresh(messages:textView:)`; always false before iOS 18.4.
  func update(conversation: ChatSmartReplyConversation?, textView: UITextView?) -> Bool {
    guard #available(iOS 18.4, *) else { return false }
    let changed = conversation != self.conversation || textView !== attachedTextView
    self.conversation = conversation
    return changed
  }

  /// Rebuilds the context from the transcript and hands it to the text view
  /// when it differs from what the keyboard already has.
  func refresh<Message: UnifiedChatMessage>(messages: [Message], textView: UITextView?) {
    guard #available(iOS 18.4, *) else { return }
    if attachedTextView !== textView {
      detach()
      attachedTextView = textView
    }
    guard let textView else { return }
    let snapshot = conversation.map {
      ChatSmartReplyContextBuilder.snapshot(for: $0, messages: messages)
    }
    guard snapshot != attachedSnapshot else { return }
    attachedSnapshot = snapshot
    let context = snapshot.map(ChatSmartReplyContextFactory.makeContext(from:))
    apply(context, to: textView)
    let entryCount = snapshot?.entries.count ?? 0
    Self.logger.debug("Updated reply-suggestion context: \(entryCount, privacy: .public) messages")
  }

  /// Takes the context off the text view it was attached to.
  private func detach() {
    guard #available(iOS 18.4, *) else { return }
    defer {
      attachedTextView = nil
      attachedSnapshot = nil
    }
    guard let textView = attachedTextView, attachedSnapshot != nil else { return }
    apply(nil, to: textView)
  }

  @available(iOS 18.4, *)
  private func apply(_ context: UIConversationContext?, to textView: UITextView) {
    textView.conversationContext = context
    // The keyboard reads the context once per session; an open keyboard is told.
    if textView.isFirstResponder {
      textView.inputDelegate?.conversationContext(context, didChange: textView)
    }
  }
}

// MARK: - UIKit Context

@available(iOS 18.4, *)
enum ChatSmartReplyContextFactory {
  static func makeContext(from snapshot: ChatSmartReplySnapshot) -> UIMessageConversationContext {
    let context = UIMessageConversationContext()
    context.threadIdentifier = snapshot.threadID
    context.selfIdentifiers = snapshot.selfIDs
    context.responsePrimaryRecipientIdentifiers = snapshot.replyRecipientIDs
    context.participantNameByIdentifier = snapshot.participantNames.mapValues(nameComponents(for:))
    context.entries = snapshot.entries.map { item -> UIConversationContext.Entry in
      let entry = UIMessageConversationContext.MessageEntry()
      entry.entryIdentifier = item.id
      entry.text = item.text
      entry.senderIdentifier = item.senderID
      entry.primaryRecipientIdentifiers = snapshot.recipientIDs(of: item)
      entry.sentDate = item.sentAt
      entry.replyThreadIdentifier = item.replyToID
      entry.wasSentBySelf = item.isFromSelf
      entry.dataKind = .text
      return entry
    }
    return context
  }

  static func nameComponents(for displayName: String) -> PersonNameComponents {
    if let parsed = PersonNameComponentsFormatter().personNameComponents(from: displayName),
       parsed.givenName != nil || parsed.familyName != nil {
      return parsed
    }
    var components = PersonNameComponents()
    components.givenName = displayName
    return components
  }
}
#endif
