import SwiftUI
import NukeUI
import CatbirdMLSCore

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

enum UnifiedMessageGrouping {
  private static let defaultMaxGap: TimeInterval = 5 * 60

  static func groupPosition<Message: UnifiedChatMessage>(
    for messageID: String,
    in messages: [Message],
    maxGap: TimeInterval = defaultMaxGap
  ) -> UnifiedMessageGroupPosition {
    // Items are keyed by diffableID (stable across the pending→confirmed send
    // handover); fall back to the real id for callers that pass it directly.
    guard let index = messages.firstIndex(where: { $0.diffableID == messageID || $0.id == messageID })
    else { return .single }
    return groupPosition(for: index, in: messages, maxGap: maxGap)
  }

  static func groupPosition<Message: UnifiedChatMessage>(
    for index: Int,
    in messages: [Message],
    maxGap: TimeInterval = defaultMaxGap
  ) -> UnifiedMessageGroupPosition {
    guard messages.indices.contains(index) else { return .single }

    let current = messages[index]

    let prevIsGrouped: Bool = {
      guard index > messages.startIndex else { return false }
      return canGroup(messages[index - 1], current, maxGap: maxGap)
    }()

    let nextIsGrouped: Bool = {
      let nextIndex = index + 1
      guard messages.indices.contains(nextIndex) else { return false }
      return canGroup(current, messages[nextIndex], maxGap: maxGap)
    }()

    switch (prevIsGrouped, nextIsGrouped) {
    case (false, false): return .single
    case (false, true): return .first
    case (true, true): return .middle
    case (true, false): return .last
    }
  }

  private static func canGroup<Message: UnifiedChatMessage>(
    _ earlier: Message,
    _ later: Message,
    maxGap: TimeInterval
  ) -> Bool {
    guard earlier.senderID == later.senderID else { return false }
    guard earlier.isFromCurrentUser == later.isFromCurrentUser else { return false }

    let gap = abs(later.sentAt.timeIntervalSince(earlier.sentAt))
    return gap <= maxGap
  }
}

/// Unified message bubble component with Liquid Glass support for iOS 26+
struct UnifiedMessageBubble<Message: UnifiedChatMessage>: View {
  let message: Message
  @Binding var navigationPath: NavigationPath
  var onReactionTapped: ((String) -> Void)?
  var onAddReaction: ((String) -> Void)?
  var onRequestEmojiPicker: ((String) -> Void)?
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
  @Environment(AppState.self) private var appState
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.displayScale) private var displayScale

  @State private var bubbleGlobalFrame: CGRect = .zero
  @State private var showingMLSErrorDetails = false
  private let cornerRadius: CGFloat = 18
  private let maxBubbleWidth: CGFloat = 280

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

  /// A media-only shared post shows its own Radius.md card chrome (`.catbirdCard(.embed)`),
  /// so the surface clips to that radius instead of trimming the card's hairline.
  private var surfaceCornerRadius: CGFloat {
    guard isMediaOnly, let embed = message.embed else { return cornerRadius }
    switch embed {
    case .blueskyRecord, .post:
      return Radius.md.value
    default:
      return cornerRadius
    }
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
        .padding(.vertical, 4)
      }
    } else {
      HStack(alignment: .bottom, spacing: 8) {
        if message.isFromCurrentUser {
          Spacer(minLength: 50)
          messageContent
        } else {
          if showSenderInfo {
            if groupPosition.showsAvatar {
              avatarView
            } else {
              avatarPlaceholderSpacer
            }
          }
          messageContent
          Spacer(minLength: 50)
        }
      }
      .padding(.horizontal, 12)
      .padding(.top, groupPosition.isFirstInGroup ? 4 : 1)
      .padding(.bottom, groupPosition.isLastInGroup ? 4 : 1)
    }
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
        .frame(width: 32, height: 32)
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
      .fill(Color.gray.opacity(0.3))
      .frame(width: 32, height: 32)
      .overlay {
        Text(verbatim: message.senderDisplayName?.prefix(1).localizedUppercase ?? "?")
          .appFont(AppTextRole.caption)
          .fontWeight(.medium)
          .foregroundStyle(.secondary)
      }
  }

  private var bubbleAccessibilityLabel: String {
    let sender = message.isFromCurrentUser
      ? String(localized: "You", comment: "Sender label for the current user's own message")
      : (message.senderDisplayName ?? "")
    let time = message.sentAt.formatted(date: .omitted, time: .shortened)
    return [sender, message.text, time].filter { !$0.isEmpty }.joined(separator: ", ")
  }

  private var avatarPlaceholderSpacer: some View {
    Color.clear
      .frame(width: 32, height: 32)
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
        ChatMessageContextMenuAnchor(cornerRadius: surfaceCornerRadius, onUpdate: onContextMenuAnchor)
      }
    }
    #else
    content
    #endif
  }

  // MARK: - Message Content

  @ViewBuilder
  private var messageContent: some View {
    VStack(alignment: message.isFromCurrentUser ? .trailing : .leading, spacing: 4) {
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
            cornerRadius: cornerRadius,
            colorScheme: colorScheme,
            themeManager: appState.themeManager,
            showFill: !isMediaOnly
          )
          .clipShape(RoundedRectangle(cornerRadius: surfaceCornerRadius, style: .continuous))
      )
      let gesturedSurface = SwipeToReplyContainer(
        isFromCurrentUser: message.isFromCurrentUser,
        enabled: replyAction != nil,
        onReply: replyAction
      ) {
        bubbleSurface
      }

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
      // VoiceOver can't perform the swipe-to-reply or long-press gestures,
      // so expose them as named actions on the bubble.
      .modifier(BubbleAccessibilityModifier(
        label: bubbleAccessibilityLabel,
        combinesChildren: message.embed == nil,
        onReply: replyAction,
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
      }

      // Timestamp and status
      if groupPosition.isLastInGroup {
        HStack(spacing: 4) {
          Text(message.sentAt, style: .time)
            .appFont(AppTextRole.caption2)
            .foregroundStyle(.secondary)

          if message.isEdited {
            Text("(edited)")
              .appFont(AppTextRole.caption2)
              .foregroundStyle(.secondary)
          }

          if message.isFromCurrentUser {
            // Fixed-width slot: the indicator changing (clock → blank → read
            // checks) must never shift the timestamp row's layout.
            sendStateIndicator
              .frame(width: 16, alignment: .leading)
              .animation(.easeInOut(duration: 0.18), value: message.sendState)
          }
        }
      }

      // Status & retry affordance for in-flight / failed states
      if message.isFromCurrentUser {
        switch message.sendState {
        case .retrying(let attempt, let nextAttemptAt, let reason):
          HStack(spacing: 4) {
            Image(systemName: "arrow.clockwise")
              .appFont(AppTextRole.caption2)
            let remaining = max(1, Int(ceil(nextAttemptAt.timeIntervalSinceNow)))
            Text(
              "\(reason) (retrying in \(remaining)s, attempt \(attempt))",
              comment: "Status below an outgoing message being retried. %1$@ is the reason, %2$lld is seconds remaining, %3$lld is attempt number."
            )
              .appFont(AppTextRole.caption)
          }
          .foregroundStyle(.secondary)
          .accessibilityLabel("Retrying message send: \(reason)")

        case .waitingForPeer(let reason):
          HStack(spacing: 4) {
            Image(systemName: "person.crop.circle.badge.clock")
              .appFont(AppTextRole.caption2)
            Text(reason)
              .appFont(AppTextRole.caption)
          }
          .foregroundStyle(.orange)
          .accessibilityLabel("Waiting for peer device action: \(reason)")

        case .failed(let reason):
          Button {
            onRetry?()
          } label: {
            HStack(spacing: 4) {
              Image(systemName: "exclamationmark.circle.fill")
              Text("Not delivered: \(reason). Tap to retry.")
            }
            .appFont(AppTextRole.caption)
            .foregroundStyle(.red)
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Message failed to send: \(reason)")
          .accessibilityHint("Tap to retry sending this message")

        default:
          EmptyView()
        }
      }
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

    let horizontalPadding: CGFloat = isMediaOnly ? 0 : (isAudioOnly ? 4 : 14)
    let verticalPadding: CGFloat = isMediaOnly ? 0 : (isAudioOnly ? 4 : 10)

    let bubble = BubbleWidthLimiter(maxWidth: maxBubbleWidth) {
      VStack(alignment: .leading, spacing: 8) {
        if message.isTombstone {
          HStack(spacing: 6) {
            Image(systemName: "trash")
              .foregroundStyle(message.isFromCurrentUser ? .white.opacity(0.7) : .secondary)
            Text("This message was deleted")
              .italic()
              .foregroundStyle(message.isFromCurrentUser ? .white.opacity(0.8) : .secondary)
          }
        } else if mlsDebugInfo != nil {
          HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
              .appFont(AppTextRole.caption)
              .foregroundStyle(.orange)
            Text("Message unavailable")
              .appFont(AppTextRole.caption)
              .foregroundStyle(message.isFromCurrentUser ? .white.opacity(0.85) : .secondary)
            Spacer(minLength: 0)
            Image(systemName: "info.circle")
              .appFont(AppTextRole.caption)
              .foregroundStyle(message.isFromCurrentUser ? .white.opacity(0.85) : .secondary)
          }
          .accessibilityHint("Tap for error details")
        }
        // Reply preview inside bubble
        if !message.isTombstone, let reply = message.replyContext {
          replyPreviewInsideBubble(reply)
        }

        // Embed preview
        if !message.isTombstone, let embed = message.embed {
          UnifiedEmbedView(
            embed: embed,
            isOwnMessage: message.isFromCurrentUser,
            mlsConversationID: (message as? MLSMessageAdapter)?.conversationID,
            navigationPath: $navigationPath
          )
            .frame(maxWidth: maxBubbleWidth)
        }

        // Message text
        if !message.isTombstone, !message.text.isEmpty {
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
      HStack(spacing: 8) {
        RoundedRectangle(cornerRadius: 1.5)
          .fill(message.isFromCurrentUser ? Color.white.opacity(0.8) : Color.accentColor)
          .frame(width: 3)

        VStack(alignment: .leading, spacing: 2) {
          if let name = reply.senderDisplayName {
            Text(name)
              .appFont(AppTextRole.caption2)
              .fontWeight(.semibold)
              .foregroundStyle(message.isFromCurrentUser ? Color.white.opacity(0.9) : Color.primary)
              .lineLimit(1)
          }

          Text(reply.previewText)
            .appFont(AppTextRole.caption2)
            .foregroundStyle(message.isFromCurrentUser ? Color.white.opacity(0.75) : Color.secondary)
            .lineLimit(2)
        }
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 6)
      .background(
        RoundedRectangle(cornerRadius: 8, style: .continuous)
          .fill(message.isFromCurrentUser ? Color.black.opacity(0.15) : Color.secondary.opacity(0.12))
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
        List {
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
        VStack(alignment: .leading, spacing: 4) {
          Text(label)
            .appFont(AppTextRole.footnote)
            .foregroundStyle(.secondary)
          Text(verbatim: value)
            .appFont(AppTextRole.body)
            .textSelection(.enabled)
        }
        .padding(.vertical, 2)
      }
    }
  }

  // MARK: - Send State Indicator

  @ViewBuilder
  private var sendStateIndicator: some View {
    switch message.sendState {
    case .sending:
      Image(systemName: "clock")
        .appFont(AppTextRole.caption2)
        .foregroundStyle(.secondary)
        .symbolEffect(.pulse)
    case .retrying:
      Image(systemName: "arrow.clockwise")
        .appFont(AppTextRole.caption2)
        .foregroundStyle(.orange)
        .symbolEffect(.rotate)
    case .waitingForPeer:
      Image(systemName: "person.crop.circle.badge.clock")
        .appFont(AppTextRole.caption2)
        .foregroundStyle(.orange)
    case .sent, .delivered:
      EmptyView()
    case .read:
      Image(systemName: "checkmark")
        .appFont(AppTextRole.caption2)
        .foregroundStyle(Color.accentColor)
        .overlay {
          Image(systemName: "checkmark")
            .appFont(AppTextRole.caption2)
            .foregroundStyle(Color.accentColor)
            .offset(x: 4)
        }
    case .failed:
      Image(systemName: "exclamationmark.circle.fill")
        .appFont(AppTextRole.caption2)
        .foregroundStyle(.red)
    }
  }
}

// MARK: - Layout Helpers

struct BubbleWidthLimiter: Layout {
  let maxWidth: CGFloat

  func sizeThatFits(
    proposal: ProposedViewSize,
    subviews: Subviews,
    cache: inout ()
  ) -> CGSize {
    guard let subview = subviews.first else { return .zero }

    let effectiveMaxWidth = min(maxWidth, proposal.width ?? maxWidth)
    guard effectiveMaxWidth.isFinite, effectiveMaxWidth > 0 else { return .zero }

    // Use the ideal size only to choose a hugging width. Its height is not
    // reliable for capped embeds until they receive a concrete width.
    let naturalSize = subview.sizeThatFits(.unspecified)
    let width: CGFloat
    let constrainedHeight: CGFloat?
    if naturalSize.width.isFinite, naturalSize.width < effectiveMaxWidth {
      width = max(naturalSize.width, 0)
      constrainedHeight = nil
    } else {
      let constrainedSize = subview.sizeThatFits(
        ProposedViewSize(width: effectiveMaxWidth, height: nil)
      )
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
      let placedSize = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
      height = placedSize.height.isFinite ? max(placedSize.height, 0) : 0
    }
    return CGSize(width: width, height: height)
  }

  func placeSubviews(
    in bounds: CGRect,
    proposal: ProposedViewSize,
    subviews: Subviews,
    cache: inout ()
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

private struct SwipeToReplyContainer<Content: View>: View {
  let isFromCurrentUser: Bool
  let enabled: Bool
  let onReply: (() -> Void)?
  @ViewBuilder let content: () -> Content

  @Environment(\.layoutDirection) private var layoutDirection
  @State private var dragOffset: CGFloat = 0
  @State private var hasTriggeredHaptic = false

  private var swipesNegativeInScreenSpace: Bool {
    layoutDirection == .rightToLeft ? !isFromCurrentUser : isFromCurrentUser
  }

  var body: some View {
    // Masking the gesture instead of dropping it keeps the bubble's view identity
    // when `enabled` changes, such as when a pending send is confirmed.
    content()
      .offset(x: dragOffset)
      .gesture(
        DragGesture(minimumDistance: 15)
          .onChanged { value in
            let translation = value.translation.width
            if abs(value.translation.height) < abs(translation) {
              let validTranslation = swipesNegativeInScreenSpace ? min(0, translation) : max(0, translation)
              let damped = validTranslation * 0.4
              dragOffset = damped
              let isArmed = swipesNegativeInScreenSpace ? damped <= -30 : damped >= 30
              if isArmed && !hasTriggeredHaptic {
                PlatformHaptics.light()
                hasTriggeredHaptic = true
              } else if !isArmed && hasTriggeredHaptic {
                hasTriggeredHaptic = false
              }
            }
          }
          .onEnded { _ in
            let isArmed = swipesNegativeInScreenSpace ? dragOffset <= -30 : dragOffset >= 30
            if isArmed {
              onReply?()
            }
            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) {
              dragOffset = 0
              hasTriggeredHaptic = false
            }
          },
        including: enabled && onReply != nil ? .all : .subviews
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
  let label: String
  let combinesChildren: Bool
  let onReply: (() -> Void)?
  let onMoreActions: (() -> Void)?

  func body(content: Content) -> some View {
    content
      .accessibilityElement(children: combinesChildren ? .combine : .contain)
      .modifier(LabelIfCombined(label: label, isCombined: combinesChildren))
      .accessibilityActions {
        if let onReply {
          Button(String(localized: "chat.message.reply.action", defaultValue: "Reply", comment: "Action to reply to a chat message (a verb, not the noun)."), action: onReply)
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

  @Environment(AppState.self) private var appState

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

  let quickReactions: [String]
  let onReactionSelected: (String) -> Void
  let onMoreTapped: () -> Void

  var body: some View {
    let content = HStack(spacing: 8) {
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
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)

    if #available(iOS 26.0, macOS 26.0, *) {
      content
        .glassEffect(.regular.interactive())
        .shadow(color: .black.opacity(0.15), radius: 8, x: 0, y: 4)
    } else {
      content
        .background(
          Capsule()
            .fill(.ultraThinMaterial)
        )
        .shadow(color: .black.opacity(0.15), radius: 8, x: 0, y: 4)
    }
  }
}

/// Button style for reaction bar items
private struct ReactionButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .frame(width: 36, height: 36)
      .scaleEffect(configuration.isPressed ? 1.3 : 1.0)
      .animation(.spring(response: 0.2, dampingFraction: 0.6), value: configuration.isPressed)
  }
}

// MARK: - iMessage-Style Bubble Background

private extension View {
  @ViewBuilder
  func bubbleBackground(
    isCurrentUser: Bool,
    cornerRadius: CGFloat,
    colorScheme: ColorScheme,
    themeManager: ThemeManager,
    showFill: Bool = true
  ) -> some View {
    if showFill {
      self.background(
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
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
  /// Incoming bubbles step up from the Dim and Black transcript backgrounds.
  static func incomingBubbleFill(_ themeManager: ThemeManager, colorScheme: ColorScheme) -> Color {
    guard themeManager.isDarkMode(for: colorScheme) else { return Color(white: 0.93) }
    switch themeManager.darkThemeMode {
    case .dim:
      return .dynamicTertiaryBackground(themeManager, currentScheme: colorScheme)
    case .black:
      return Color(white: 0.17)
    }
  }
}

// MARK: - Preview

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

  return VStack(spacing: 16) {
    UnifiedMessageBubble(
      message: PreviewMessage(),
      navigationPath: .constant(NavigationPath())
    )
    UnifiedMessageBubble(
      message: PreviewMessage(
        text: "This is my reply!",
        isFromCurrentUser: true
      ),
      navigationPath: .constant(NavigationPath())
    )
  }
  .padding()
  .previewWithAuthenticatedState()
}
