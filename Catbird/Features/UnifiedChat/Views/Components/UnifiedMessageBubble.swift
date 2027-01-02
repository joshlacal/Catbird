import SwiftUI
import NukeUI

enum UnifiedMessageGroupPosition: Sendable {
  case single
  case first
  case middle
  case last

  var isFirstInGroup: Bool { self == .single || self == .first }
  var isLastInGroup: Bool { self == .single || self == .last }

  /// For incoming messages, we show the avatar at the end of a grouped run (iMessage-style).
  var showsAvatar: Bool { isLastInGroup }
}

/// Run grouping for callers that ask about one message at a time. The iOS
/// transcript builds a `ChatTranscriptPlan` instead, which applies the same rule.
enum UnifiedMessageGrouping {
  static func groupPosition<Message: UnifiedChatMessage>(
    for messageID: String,
    in messages: [Message]
  ) -> UnifiedMessageGroupPosition {
    // Items are keyed by diffableID (stable across the pending→confirmed send
    // handover); fall back to the real id for callers that pass it directly.
    guard let index = messages.firstIndex(where: { $0.diffableID == messageID || $0.id == messageID })
    else { return .single }
    return groupPosition(for: index, in: messages)
  }

  static func groupPosition<Message: UnifiedChatMessage>(
    for index: Int,
    in messages: [Message],
    calendar: Calendar = .current
  ) -> UnifiedMessageGroupPosition {
    guard messages.indices.contains(index) else { return .single }
    let current = messages[index]
    let joinsPrevious = index > messages.startIndex
      && canGroup(messages[index - 1], current, calendar: calendar)
    let joinsNext = index + 1 < messages.endIndex
      && canGroup(current, messages[index + 1], calendar: calendar)
    return UnifiedMessageGroupPosition(joinsPrevious: joinsPrevious, joinsNext: joinsNext)
  }

  /// System events, collapsed system groups, history boundaries and tombstones
  /// stand alone and end the runs on either side of them.
  static func joinsRuns<Message: UnifiedChatMessage>(_ message: Message) -> Bool {
    !message.isSystemMessage && !message.isSystemGroup && !message.isTombstone
      && !message.id.hasPrefix("hb-")
  }

  private static func canGroup<Message: UnifiedChatMessage>(
    _ earlier: Message,
    _ later: Message,
    calendar: Calendar
  ) -> Bool {
    guard joinsRuns(earlier), joinsRuns(later) else { return false }
    guard earlier.senderID == later.senderID else { return false }
    guard earlier.isFromCurrentUser == later.isFromCurrentUser else { return false }
    return !ChatTimestampSeparatorRule.needsSeparator(
      previous: earlier.sentAt, current: later.sentAt, calendar: calendar
    )
  }
}

/// Unified message bubble component with Liquid Glass support for iOS 26+
struct UnifiedMessageBubble<Message: UnifiedChatMessage>: View {
  let message: Message
  @Binding var navigationPath: CatbirdNavigationPath
  var onReactionTapped: ((String) -> Void)?
  var onLongPress: ((CGRect) -> Void)?
  var onMoreActions: (() -> Void)?
  #if os(iOS)
  var onContextMenuAnchor: ((ChatMessageContextMenuAnchorView) -> Void)?
  #endif
  var onReactionLongPress: (() -> Void)?
  var onReply: (() -> Void)?
  var onReplyTapped: ((String) -> Void)?
  var onToggleGroup: (() -> Void)?
  /// Invoked when the user taps the retry affordance on a failed send (WS-6.5).
  var onRetry: (() -> Void)?
  var showSenderInfo: Bool = true
  /// Sender names label message runs in group chats; 1:1 chats already name
  /// the other person in the title.
  var showSenderName: Bool = true
  var groupPosition: UnifiedMessageGroupPosition = .single
  /// True for the newest outgoing message, which shows "Sending…", "Sent" and so on.
  var ownsStatusLine: Bool = false
  /// Tapping the bubble shows its exact time underneath; nil turns that off.
  var timeReveal: ChatTimeRevealModel?
  /// Double-tapping the bubble toggles this emoji's reaction (the heart); nil turns it off.
  var onDoubleTapReaction: ((String) -> Void)?
  /// Hides this bubble while its long-press menu shows a lifted copy of it.
  var menuLift: ChatMessageMenuLift?
  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.displayScale) private var displayScale

  @State private var bubbleGlobalFrame: CGRect = .zero
  @State private var showingMLSErrorDetails = false
  @State private var isLocalBlockedMessageRevealed = false
  private let maxBubbleWidth: CGFloat = ChatBubbleWidth.maximum

  private var showsCollapsedLocalBlockPlaceholder: Bool {
    message.isCollapsedByLocalBlock && !isLocalBlockedMessageRevealed
  }

  private var mlsMessageTextIdentifier: String? {
    guard message is MLSMessageAdapter else { return nil }
    return message.isFromCurrentUser ? "mls.messageText.outgoing" : "mls.messageText.incoming"
  }

  /// True when the message is just an image, GIF or shared post with no text, reply or
  /// MLS error. Media-only bubbles drop the bubble chrome — the embed surface IS the bubble.
  private var isMediaOnly: Bool {
    guard !message.isTombstone else { return false }
    guard message.text.isEmpty else { return false }
    if (message as? MLSMessageAdapter)?.debugInfo != nil { return false }
    guard message.replyContext == nil else { return false }
    guard let embed = message.embed else { return false }
    switch embed {
    case .image, .gif, .blueskyRecord, .post:
      return true
    default:
      return false
    }
  }

  /// A few emoji and nothing else draw large without a bubble. A reply, an
  /// embed or an edited marker keeps the bubble.
  private var isEmojiOnly: Bool {
    guard !message.isTombstone, !message.isEdited else { return false }
    guard message.replyContext == nil, message.embed == nil else { return false }
    if (message as? MLSMessageAdapter)?.debugInfo != nil { return false }
    return ChatEmojiOnlyText.isEmojiOnly(message.text)
  }

  /// Text, image and GIF bubbles take the grouped run shape. A media-only shared
  /// post shows its own Radius.md card chrome (`.catbirdCard(.embed)`), so the
  /// surface keeps that uniform radius and the card's hairline stays even.
  private var surfaceCorners: ChatBubbleCorners {
    if isMediaOnly, let embed = message.embed {
      switch embed {
      case .blueskyRecord, .post:
        return .uniform(.md)
      default:
        break
      }
    }
    return .grouped(position: groupPosition, isOutgoing: message.isFromCurrentUser)
  }

  private var isTimeExpanded: Bool {
    timeReveal?.isExpanded(message.diffableID) ?? false
  }

  private var status: ChatMessageStatus? {
    guard message.isFromCurrentUser, !message.isTombstone else { return nil }
    return ChatMessageStatus.resolve(message.sendState, ownsStatusLine: ownsStatusLine)
  }

  var body: some View {
    if message.isSystemMessage {
      if let blueskyMsg = message as? BlueskyMessageAdapter {
        UnifiedSystemMessageView(
          message: blueskyMsg,
          navigationPath: $navigationPath,
          onToggleGroup: onToggleGroup
        )
      } else {
        HStack {
          Spacer()
          Text(message.text)
            .appFont(AppTextRole.caption)
            .foregroundStyle(.secondary)
          Spacer()
        }
        .padding(.vertical, Space.xs)
      }
    } else {
      // Tight inside a run, a clear gap between runs.
      ChatMessageRowLayout(
        isOutgoing: message.isFromCurrentUser,
        avatarColumnWidth: showsAvatarColumn ? AvatarSize.sm : 0
      ) {
        if showsAvatarColumn {
          if groupPosition.showsAvatar {
            avatarView
          } else {
            avatarPlaceholderSpacer
          }
        }
        messageContent
      }
      .padding(.top, groupPosition.isFirstInGroup ? Space.sm : 0)
      .padding(.bottom, groupPosition.isLastInGroup ? Space.xs : Space.hairline)
    }
  }

  private var showsAvatarColumn: Bool {
    showSenderInfo && !message.isFromCurrentUser
  }

  // MARK: - Avatar

  @ViewBuilder
  private var avatarView: some View {
    Button {
      navigationPath.append(NavigationDestination.profile(message.senderID))
    } label: {
      if let avatarURL = message.senderAvatarURL {
        let request = ImageRequestFactory.avatar(avatarURL, pointSize: 32, scale: displayScale)
        LazyImage(request: request) { state in
          if let image = state.image {
            image
              .resizable()
              .scaledToFill()
          } else {
            placeholderAvatar
          }
        }
        .frame(width: AvatarSize.sm, height: AvatarSize.sm)
        .clipShape(Circle())
      } else {
        placeholderAvatar
      }
    }
    .buttonStyle(.plain)
    .accessibilityLabel(
      message.senderDisplayName.map {
        Text("View \($0)’s profile", comment: "Accessibility label on a chat message avatar. %@ is the sender's name.")
      } ?? Text("View profile", comment: "Accessibility label on a chat message avatar when sender name is unavailable")
    )
  }

  private var placeholderAvatar: some View {
    Circle()
      .fill(theme.surface(.elevated))
      .frame(width: AvatarSize.sm, height: AvatarSize.sm)
      .overlay {
        Text(verbatim: message.senderDisplayName?.prefix(1).localizedUppercase ?? "?")
          .appFont(AppTextRole.caption)
          .fontWeight(.medium)
          .foregroundStyle(.secondary)
      }
  }

  private var bubbleAccessibilityText: ChatBubbleAccessibilityText {
    let sender = message.isFromCurrentUser
      ? String(localized: "You", comment: "Sender label for the current user's own message")
      : (message.senderDisplayName ?? "")
    return ChatBubbleAccessibilityText(
      sender: sender,
      text: message.text,
      time: ChatTimestampFormatter.label(for: message.sentAt),
      hasEmbed: message.embed != nil,
      isHidden: showsCollapsedLocalBlockPlaceholder
    )
  }

  private var avatarPlaceholderSpacer: some View {
    Color.clear
      .frame(width: AvatarSize.sm, height: AvatarSize.sm)
  }

  private var accessibleMoreActions: (() -> Void)? {
    guard !message.isTombstone else { return nil }
    if let onMoreActions { return onMoreActions }
    return reactionLongPress.map { callback in { callback(bubbleGlobalFrame) } }
  }

  /// Long-pressing opens the quick reaction bar, which a message that cannot take
  /// reactions (a send the server has not confirmed) does not offer.
  private var reactionLongPress: ((CGRect) -> Void)? {
    message.canReact ? onLongPress : nil
  }

  /// The reaction a double-tap toggles, when this message can take one.
  private var doubleTapReaction: (() -> Void)? {
    guard let onDoubleTapReaction, let emoji = ChatQuickReaction.doubleTapReaction(for: message) else { return nil }
    return { onDoubleTapReaction(emoji) }
  }

  /// Plain bubble chrome: a double-tap toggles the heart, and a single tap
  /// (which waits for the double-tap to fail) toggles the exact time. Links,
  /// reply previews, shared posts, media and voice controls are child
  /// gestures, so they act first and never wait on either.
  private var bubbleChromeTap: AnyGesture<Void> {
    let reveal = TapGesture().onEnded { timeReveal?.toggle(message.diffableID) }
    guard let doubleTapReaction else { return AnyGesture(reveal) }
    return AnyGesture(
      TapGesture(count: 2).onEnded { doubleTapReaction() }
        .exclusively(before: reveal)
        .map { _ in () }
    )
  }

  /// Off for a message with an embed: in a hosted transcript cell the bubble's
  /// tap wins over a shared post's own button, so tapping the post would only
  /// toggle the time and never open it. The embed handles its own taps.
  private var bubbleChromeTapEnabled: Bool {
    !message.isTombstone && message.embed == nil && (timeReveal != nil || doubleTapReaction != nil)
  }

  /// Swipe-to-reply and the VoiceOver Reply action, for messages a reply may name.
  private var replyAction: (() -> Void)? {
    guard !message.isTombstone, message.canReply else { return nil }
    return onReply
  }

  @ViewBuilder
  private func menuAnchoredSurface<Content: View>(_ content: Content) -> some View {
    #if os(iOS)
    content.background {
      if let onContextMenuAnchor {
        ChatMessageContextMenuAnchor(corners: surfaceCorners, onUpdate: onContextMenuAnchor)
      }
    }
    #else
    content
    #endif
  }

  // MARK: - Message Content

  @ViewBuilder
  private var messageContent: some View {
    VStack(alignment: message.isFromCurrentUser ? .trailing : .leading, spacing: Space.xs) {
      // Sender name for group chats
      // Whether the row exists is decided from data known at first render; a
      // name that resolves later fills the reserved line instead of resizing it.
      if showSenderInfo, showSenderName, groupPosition.isFirstInGroup, !message.isFromCurrentUser {
        Text(verbatim: message.senderDisplayName ?? "\u{00A0}")
          .appFont(AppTextRole.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .padding(.leading, Space.xs)
          .accessibilityHidden(message.senderDisplayName == nil)
      }

      let bubbleSurface = menuAnchoredSurface(
        bubbleContent
          .bubbleBackground(
            isCurrentUser: message.isFromCurrentUser,
            corners: surfaceCorners,
            colorScheme: colorScheme,
            themeManager: appState.themeManager,
            showFill: !isMediaOnly && !isEmojiOnly
          )
          .modifier(BubbleClip(corners: surfaceCorners, isClipped: !isEmojiOnly))
          .opacity(menuLift?.isLifted(message.diffableID) == true ? 0 : 1)
          .contentShape(ChatBubbleHitShape())
          .gesture(bubbleChromeTap, including: bubbleChromeTapEnabled ? .all : .subviews)
      )
      // Swipe-to-reply is a UIKit pan on the transcript (ChatSwipeToReplyController).
      let gesturedSurface = bubbleSurface

      Group {
        if onLongPress != nil, !message.isTombstone {
          gesturedSurface
            .background(
              GeometryReader { proxy in
                Color.clear
                  .preference(key: BubbleFramePreferenceKey.self, value: proxy.frame(in: .global))
              }
            )
            .onPreferenceChange(BubbleFramePreferenceKey.self) { newFrame in
              if bubbleGlobalFrame != newFrame {
                bubbleGlobalFrame = newFrame
              }
            }
            .onLongPressGesture {
              // Gated in the action, not the branch, so the bubble keeps its
              // view identity when a pending send is confirmed.
              reactionLongPress?(bubbleGlobalFrame)
            }
        } else {
          gesturedSurface
        }
      }
      // VoiceOver can't perform the swipe-to-reply, double-tap or long-press
      // gestures, so expose them as named actions on the bubble.
      .modifier(BubbleAccessibilityModifier(
        text: bubbleAccessibilityText,
        onReply: replyAction,
        heartAction: doubleTapReaction.map { action in
          (title: heartActionTitle, perform: action)
        },
        onMoreActions: accessibleMoreActions
      ))
      .accessibilityIdentifier("chat.message.\(message.diffableID)")

      // Reactions
      if !message.reactions.isEmpty, !message.isTombstone {
        UnifiedMessageReactions(
          reactions: message.reactions,
          isCurrentUser: message.isFromCurrentUser,
          onReactionTapped: { emoji in
            onReactionTapped?(emoji)
          },
          onReactionLongPress: onReactionLongPress.map { action in
            { _ in action() }
          }
        )
        .catbirdTransition(
          .scale(
            scale: 0.5,
            anchor: message.isFromCurrentUser ? .topTrailing : .topLeading
          ).combined(with: .opacity)
        )
      }

      messageFooter
    }
    .catbirdAnimation(Motion.enter, value: isTimeExpanded)
    // The first chip pops in with the row; later chips animate inside the row.
    .catbirdAnimation(.emphasis, value: message.reactions.isEmpty)
  }

  private var heartActionTitle: String {
    ChatQuickReaction.picksRemove(ChatQuickReaction.doubleTapEmoji, on: message)
      ? String(localized: "chat.message.heart.remove", defaultValue: "Remove Heart", comment: "Accessibility action that removes the current user's heart reaction from a chat message.")
      : String(localized: "chat.message.heart.add", defaultValue: "Heart", comment: "Accessibility action that adds a heart reaction to a chat message, like double-tapping it.")
  }

  /// The exact time (when revealed), the edited marker and the status line.
  @ViewBuilder
  private var messageFooter: some View {
    if isTimeExpanded || message.isEdited {
      HStack(spacing: Space.xs) {
        if isTimeExpanded {
          Text(verbatim: ChatTimestampFormatter.label(for: message.sentAt))
            .catbirdTransition(.opacity.combined(with: .move(edge: .top)))
        }
        if message.isEdited {
          Text("Edited", comment: "Marker under a chat message that was edited after sending.")
        }
      }
      .appFont(AppTextRole.caption2)
      .foregroundStyle(.secondary)
      .padding(.horizontal, Space.xs)
    }
    if let status {
      ChatMessageStatusLine(status: status, onRetry: onRetry)
        .padding(.horizontal, Space.xs)
    }
  }

  @ViewBuilder
  private var bubbleContent: some View {
    let mlsDebugInfo = (message as? MLSMessageAdapter)?.debugInfo

    // Audio bubbles still want compact padding (the voice player has its own chrome),
    // but other media-only bubbles drop padding entirely so the embed fills the bubble.
    let isAudioOnly: Bool = {
      guard !message.isTombstone else { return false }
      guard message.text.isEmpty, mlsDebugInfo == nil else { return false }
      if case .audio = message.embed { return true }
      return false
    }()

    let horizontalPadding: CGFloat = isMediaOnly || isEmojiOnly ? 0 : (isAudioOnly ? Space.xs : Space.lg)
    let verticalPadding: CGFloat = isMediaOnly || isEmojiOnly ? 0 : (isAudioOnly ? Space.xs : Space.sm)

    let bubble = BubbleWidthLimiter(maxWidth: maxBubbleWidth) {
      VStack(alignment: .leading, spacing: Space.sm) {
        if message.isTombstone {
          HStack(spacing: Space.sm) {
            Image(systemName: "trash")
              .foregroundStyle(message.isFromCurrentUser ? theme.onAccent : theme.text(.secondary))
            Text("This message was deleted")
              .italic()
              .foregroundStyle(message.isFromCurrentUser ? theme.onAccent : theme.text(.secondary))
          }
        } else if showsCollapsedLocalBlockPlaceholder {
          VStack(alignment: .leading, spacing: Space.xs) {
            HStack(spacing: Space.sm) {
              Image(systemName: "hand.raised.slash")
                .catbirdSymbol(.compact)
                .foregroundStyle(theme.text(.secondary))
                .accessibilityHidden(true)
              Text(
                "Message from a blocked account",
                comment: "Collapsed placeholder shown for a locally blocked sender in a workspace channel."
              )
              .appFont(AppTextRole.footnote)
              .foregroundStyle(theme.text(.secondary))
            }
            Button {
              isLocalBlockedMessageRevealed = true
            } label: {
              Text(
                "Show hidden message",
                comment: "Button to reveal a collapsed message from a locally blocked account in a channel."
              )
            }
            .buttonStyle(.catbird(.quiet, size: .sm))
            .accessibilityIdentifier("chat.message.revealBlocked")
          }
          .catbirdAnimation(Motion.instant, value: isLocalBlockedMessageRevealed)
          .accessibilityIdentifier("chat.message.blockedPlaceholder")
        } else if mlsDebugInfo != nil {
          HStack(spacing: Space.sm) {
            Image(systemName: "exclamationmark.triangle.fill")
              .appFont(AppTextRole.caption)
              .foregroundStyle(theme.semantic(.warning))
            Text("Message unavailable")
              .appFont(AppTextRole.caption)
              .foregroundStyle(message.isFromCurrentUser ? theme.onAccent : theme.text(.secondary))
            Spacer(minLength: 0)
            Image(systemName: "info.circle")
              .appFont(AppTextRole.caption)
              .foregroundStyle(message.isFromCurrentUser ? theme.onAccent : theme.text(.secondary))
          }
          .accessibilityHint("Tap for error details")
        }
        // Reply preview inside bubble
        if !message.isTombstone, !showsCollapsedLocalBlockPlaceholder, let reply = message.replyContext {
          replyPreviewInsideBubble(reply)
        }

        // Embed preview
        if !message.isTombstone, !showsCollapsedLocalBlockPlaceholder, let embed = message.embed {
          UnifiedEmbedView(
            embed: embed,
            isOwnMessage: message.isFromCurrentUser,
            mlsConversationID: (message as? MLSMessageAdapter)?.conversationID,
            navigationPath: $navigationPath
          )
          // The message menu owns long presses on the bubble, embeds included.
          .environment(\.linkCardShowsLinkMenu, false)
          .frame(maxWidth: maxBubbleWidth)
        }

        // Message text
        if showsCollapsedLocalBlockPlaceholder {
          EmptyView()
        } else if isEmojiOnly {
          Text(verbatim: message.text.trimmingCharacters(in: .whitespacesAndNewlines))
            .appFont(AppTextRole.largeTitle)
            .fixedSize()
            .accessibilityIdentifier("chat.message.emojiOnly")
        } else if !message.isTombstone, !message.text.isEmpty {
          let messageTextView = ChatRichTextView(
            attributedText: message.attributedText,
            isCurrentUser: message.isFromCurrentUser
          )
          .appFont(AppTextRole.body)
          .lineLimit(nil)
          .fixedSize(horizontal: false, vertical: true)

          if let identifier = mlsMessageTextIdentifier {
            messageTextView.accessibilityIdentifier(identifier)
          } else {
            messageTextView
          }
        }

        if message.isCollapsedByLocalBlock, isLocalBlockedMessageRevealed {
          Button {
            isLocalBlockedMessageRevealed = false
          } label: {
            Text(
              "Hide message",
              comment: "Button to re-collapse a revealed message from a locally blocked sender."
            )
          }
          .buttonStyle(.catbird(.quiet, size: .sm))
          .accessibilityIdentifier("chat.message.hideBlocked")
        }
      }
      .padding(.horizontal, horizontalPadding)
      .padding(.vertical, verticalPadding)
    }
    .contentShape(Rectangle())

    if let info = mlsDebugInfo {
      let interactiveBubble = bubble
        .onTapGesture {
          showingMLSErrorDetails = true
        }
        .sheet(isPresented: $showingMLSErrorDetails) {
          MLSMessageErrorDetailsSheet(info: info)
        }

      if message is MLSMessageAdapter {
        interactiveBubble.accessibilityElement(children: .contain)
      } else {
        interactiveBubble
      }
    } else if message is MLSMessageAdapter {
      bubble.accessibilityElement(children: .contain)
    } else {
      bubble
    }
  }

  // MARK: - Reply Preview Inside Bubble

  @ViewBuilder
  private func replyPreviewInsideBubble(_ reply: UnifiedMessageReplyContext) -> some View {
    Button {
      if reply.isTappable, let refID = reply.referencedMessageID {
        onReplyTapped?(refID)
      }
    } label: {
      HStack(spacing: Space.sm) {
        Capsule(style: .continuous)
          .fill(message.isFromCurrentUser ? theme.onAccent : theme.accentChrome)
          .frame(width: 3)

        VStack(alignment: .leading, spacing: Space.hairline) {
          if let name = reply.senderDisplayName {
            Text(name)
              .appFont(AppTextRole.caption2)
              .fontWeight(.semibold)
              .foregroundStyle(message.isFromCurrentUser ? theme.onAccent : theme.text(.primary))
              .lineLimit(1)
          }

          Text(reply.previewText)
            .appFont(AppTextRole.caption2)
            .foregroundStyle(message.isFromCurrentUser ? theme.onAccent : theme.text(.secondary))
            .lineLimit(2)
        }
        Spacer(minLength: 0)
      }
      .padding(.horizontal, Space.sm)
      .padding(.vertical, Space.xs)
      .background(
        Radius.sm.shape
          .fill(.quaternary)
      )
    }
    .buttonStyle(.plain)
    .disabled(!reply.isTappable)
  }

  // MARK: - MLS Error Details

  private struct MLSMessageErrorDetailsSheet: View {
    let info: MLSMessageAdapter.MLSMessageDebugInfo

    var body: some View {
      NavigationStack {
        SettingsList {
          Section("Error") {
            if let processingError = info.processingError {
              DetailRow(label: "Processing Error", value: processingError)
            }
            if let validation = info.validationFailureReason {
              DetailRow(label: "Validation Failure", value: validation)
            }
            if let attempts = info.processingAttempts {
              DetailRow(label: "Processing Attempts", value: "\(attempts)")
            }
          }

          Section("Details") {
            DetailRow(label: "Sent At", value: info.sentAt.formatted(date: .abbreviated, time: .standard))
          }

          #if DEBUG
          Section("Debug") {
            DetailRow(label: "Message ID", value: info.messageID)
            DetailRow(label: "Conversation ID", value: info.conversationID)
            DetailRow(label: "Sender DID", value: info.senderDID)
            if let epoch = info.epoch {
              DetailRow(label: "Epoch", value: "\(epoch)")
            }
            if let sequence = info.sequence {
              DetailRow(label: "Sequence", value: "\(sequence)")
            }
          }
          #endif
        }
        #if os(iOS)
        .listStyle(.insetGrouped)
        #else
        .listStyle(.automatic)
        #endif
        .navigationTitle("Message Error")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
      }
    }

    private struct DetailRow: View {
      let label: LocalizedStringKey
      let value: String

      var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
          Text(label)
            .appFont(AppTextRole.footnote)
            .foregroundStyle(.secondary)
          Text(verbatim: value)
            .appFont(AppTextRole.body)
            .textSelection(.enabled)
        }
        .padding(.vertical, Space.hairline)
      }
    }
  }

}

// MARK: - Layout Helpers

struct BubbleWidthLimiter: Layout {
  struct Cache {
    var naturalSize: CGSize?
    var slot0: (width: CGFloat, size: CGSize)?
    var slot1: (width: CGFloat, size: CGSize)?

    mutating func size(of subview: LayoutSubview, proposedWidth: CGFloat?) -> CGSize {
      guard let proposedWidth else {
        if let naturalSize { return naturalSize }
        let measured = subview.sizeThatFits(.unspecified)
        naturalSize = measured
        return measured
      }
      if let slot0, slot0.width == proposedWidth {
        return slot0.size
      }
      if let slot1, slot1.width == proposedWidth {
        return slot1.size
      }
      let measured = subview.sizeThatFits(ProposedViewSize(width: proposedWidth, height: nil))
      if slot0 == nil {
        slot0 = (proposedWidth, measured)
      } else {
        slot1 = (proposedWidth, measured)
      }
      return measured
    }
  }

  let maxWidth: CGFloat

  func makeCache(subviews: Subviews) -> Cache {
    Cache()
  }

  func updateCache(_ cache: inout Cache, subviews: Subviews) {
    cache = Cache()
  }

  func sizeThatFits(
    proposal: ProposedViewSize,
    subviews: Subviews,
    cache: inout Cache
  ) -> CGSize {
    guard let subview = subviews.first else { return .zero }

    let effectiveMaxWidth = min(maxWidth, proposal.width ?? maxWidth)
    guard effectiveMaxWidth.isFinite, effectiveMaxWidth > 0 else { return .zero }

    // Use the ideal size only to choose a hugging width. Its height is not
    // reliable for capped embeds until they receive a concrete width.
    let naturalSize = cache.size(of: subview, proposedWidth: nil)
    let width: CGFloat
    let constrainedHeight: CGFloat?
    if naturalSize.width.isFinite, naturalSize.width < effectiveMaxWidth {
      width = max(naturalSize.width, 0)
      constrainedHeight = nil
    } else {
      let constrainedSize = cache.size(of: subview, proposedWidth: effectiveMaxWidth)
      width = constrainedSize.width.isFinite
        ? min(max(constrainedSize.width, 0), effectiveMaxWidth)
        : effectiveMaxWidth
      constrainedHeight = (width == constrainedSize.width) ? constrainedSize.height : nil
    }

    // Match placeSubviews exactly, including when constrained content reports
    // a width below the cap. Measuring at the cap but placing more narrowly can
    // add wrapped lines that extend beyond the bubble's rounded clipping mask.
    let height: CGFloat
    if let constrainedHeight, constrainedHeight.isFinite {
      height = max(constrainedHeight, 0)
    } else {
      let placedSize = cache.size(of: subview, proposedWidth: width)
      height = placedSize.height.isFinite ? max(placedSize.height, 0) : 0
    }
    return CGSize(width: width, height: height)
  }

  func placeSubviews(
    in bounds: CGRect,
    proposal: ProposedViewSize,
    subviews: Subviews,
    cache: inout Cache
  ) {
    guard let subview = subviews.first else { return }
    // Propose nil height so fixedSize children can expand to their ideal height.
    subview.place(
      at: bounds.origin,
      anchor: .topLeading,
      proposal: ProposedViewSize(width: bounds.width, height: nil)
    )
  }
}

// MARK: - iMessage-Style Reaction Bar

private struct BubbleFramePreferenceKey: PreferenceKey {
  static var defaultValue: CGRect = .zero

  static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
    value = nextValue()
  }
}

// MARK: - Bubble Accessibility

/// Gives a message bubble one VoiceOver element (sender, text, time) plus
/// named actions for the gesture-only Reply and long-press menu. Bubbles with
/// embeds keep their children so shared posts and links stay reachable.
private struct BubbleAccessibilityModifier: ViewModifier {
  let text: ChatBubbleAccessibilityText
  let onReply: (() -> Void)?
  let heartAction: (title: String, perform: () -> Void)?
  let onMoreActions: (() -> Void)?

  func body(content: Content) -> some View {
    content
      .overlay(alignment: .bottomTrailing) {
        if let time = text.separateTimeLabel {
          // Inside the container: a trailing time element for bubbles that keep
          // their children, so VoiceOver reads the time after text and embed.
          Color.clear
            .frame(width: 1, height: 1)
            .accessibilityElement()
            .accessibilityLabel(time)
            .accessibilityAddTraits(.isStaticText)
        }
      }
      .accessibilityElement(children: text.combinesChildren ? .combine : .contain)
      .modifier(LabelIfCombined(label: text.combinedLabel, isCombined: text.combinesChildren))
      .accessibilityActions {
        if let onReply {
          Button(String(localized: "chat.message.reply.action", defaultValue: "Reply", comment: "Action to reply to a chat message (a verb, not the noun)."), action: onReply)
        }
        if let heartAction {
          Button(heartAction.title, action: heartAction.perform)
        }
        if let onMoreActions {
          Button("React and More", action: onMoreActions)
        }
      }
  }

  private struct LabelIfCombined: ViewModifier {
    let label: String
    let isCombined: Bool

    func body(content: Content) -> some View {
      if isCombined {
        content.accessibilityLabel(label)
      } else {
        content
      }
    }
  }
}

// MARK: - Chat Rich Text

struct ChatRichTextView: View {
  @Environment(SceneNavigationContext.self) private var sceneContext
  let attributedText: AttributedString
  let isCurrentUser: Bool

  var body: some View {
    Text(styledAttributedText)
      .environment(
        \.openURL,
        OpenURLAction { url in
          sceneContext.urlHandler.handle(url)
        }
      )
  }

  private var styledAttributedText: AttributedString {
    var text = attributedText
    let defaultColor: Color = isCurrentUser ? .white : .primary
    let linkColor: Color = isCurrentUser ? .white : .accentColor

    for run in Array(text.runs) {
      let range = run.range

      if run.link == nil {
        text[range].foregroundColor = defaultColor
      } else {
        text[range].foregroundColor = linkColor
        text[range].underlineStyle = text[range].underlineStyle ?? .single
      }
    }

    return text
  }
}

/// A horizontal bar of quick reaction emojis that appears on long press
struct UnifiedQuickReactionBar: View {
  static let defaultQuickReactions = ["❤️", "👍", "😂", "😲", "😢", "🔥"]
  static let buttonSpacing: CGFloat = Space.xs
  static let horizontalPadding: CGFloat = Space.sm
  static let verticalPadding: CGFloat = Space.xs

  /// Total pill width required for `reactionCount` emoji buttons plus the trailing "More" button.
  static func requiredWidth(reactionCount: Int) -> CGFloat {
    let totalButtons = max(reactionCount, 0) + 1
    let buttonsWidth = CGFloat(totalButtons) * ControlHeight.minHitTarget
    let gapsWidth = CGFloat(max(totalButtons - 1, 0)) * buttonSpacing
    return buttonsWidth + gapsWidth + (horizontalPadding * 2)
  }

  let quickReactions: [String]
  let onReactionSelected: (String) -> Void
  let onMoreTapped: () -> Void

  var body: some View {
    let content = HStack(spacing: Self.buttonSpacing) {
      ForEach(quickReactions, id: \.self) { emoji in
        Button {
          onReactionSelected(emoji)
        } label: {
          Text(emoji)
            .appFont(AppTextRole.title2)
        }
        .buttonStyle(ReactionButtonStyle())
      }

      // "More" button for full emoji picker
      Button {
        onMoreTapped()
      } label: {
        Image(systemName: "plus")
          .appFont(AppTextRole.title3).fontWeight(.medium)
          .foregroundStyle(.secondary)
      }
      .buttonStyle(ReactionButtonStyle())
      .accessibilityLabel(CatbirdAccessibilityCopy.moreReactions)
      .accessibilityIdentifier("chat.quickReaction.more")
    }
    .padding(.horizontal, Self.horizontalPadding)
    .padding(.vertical, Self.verticalPadding)

    content
      .catbirdGlass(.regular, interactive: true)
      .catbirdElevation(.floating)
  }
}

/// Button style for reaction bar items
private struct ReactionButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    ReactionButtonBody(configuration: configuration)
  }

  private struct ReactionButtonBody: View {
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.catbirdAccessibilityPolicy) private var accessibilityPolicy
    let configuration: Configuration

    var body: some View {
      let reduceMotion = accessibilityPolicy.effectiveReduceMotion(
        systemReduceMotion: systemReduceMotion
      )
      configuration.label
        .catbirdMinHitTarget()
        .scaleEffect(configuration.isPressed && !reduceMotion ? 1.3 : 1.0)
        .catbirdAnimation(
          .spring(response: 0.2, dampingFraction: 0.6),
          reducedFallback: nil,
          value: configuration.isPressed
        )
    }
  }
}

// MARK: - iMessage-Style Bubble Background

private extension View {
  @ViewBuilder
  func bubbleBackground(
    isCurrentUser: Bool,
    corners: ChatBubbleCorners,
    colorScheme: ColorScheme,
    themeManager: ThemeManager,
    showFill: Bool = true
  ) -> some View {
    if showFill {
      self.background(
        ChatBubbleShape(corners: corners)
          .fill(
            isCurrentUser
              ? Color.accentColor
              : Color.incomingBubbleFill(themeManager, colorScheme: colorScheme)
          )
      )
    } else {
      self
    }
  }
}

private extension Color {
  /// Incoming bubbles step up from the Light, Dim, and True Black transcript backgrounds.
  static func incomingBubbleFill(_ themeManager: ThemeManager, colorScheme: ColorScheme) -> Color {
    guard themeManager.isDarkMode(for: colorScheme) else {
      return .dynamicSecondaryBackground(themeManager, currentScheme: colorScheme)
    }
    return .dynamicTertiaryBackground(themeManager, currentScheme: colorScheme)
  }
}

// MARK: - Preview

#if DEBUG
#Preview {
  struct PreviewMessage: UnifiedChatMessage {
    var id: String = "1"
    var text: String = "Hello, this is a test message!"
    var senderID: String = "user1"
    var senderDisplayName: String? = "John Doe"
    var senderAvatarURL: URL?
    var sentAt: Date = Date()
    var isFromCurrentUser: Bool = false
    var reactions: [UnifiedReaction] = []
    var embed: UnifiedEmbed?
    var sendState: MessageSendState = .sent
  }

    return VStack(spacing: Space.lg) {
    UnifiedMessageBubble(
      message: PreviewMessage(),
        navigationPath: .constant(CatbirdNavigationPath())
    )
    UnifiedMessageBubble(
      message: PreviewMessage(
        text: "This is my reply!",
        isFromCurrentUser: true
      ),
        navigationPath: .constant(CatbirdNavigationPath())
    )
  }
  .padding()
  .previewWithAuthenticatedState()
}
#endif
