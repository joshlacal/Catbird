import CatbirdMLSCore
import Petrel
import SwiftUI

/// Formats private 1:1 encrypted replies to Circle Stories using only metadata
/// (Circle name and relative story time). Decrypted story bytes are never copied.
enum CircleStoryReplyFormatter {
  struct QuickReaction: Identifiable, Sendable {
    let emoji: String
    let accessibilityLabel: LocalizedStringResource

    var id: String { emoji }
  }

  static let quickReactions: [QuickReaction] = [
    QuickReaction(
      emoji: "❤️",
      accessibilityLabel: LocalizedStringResource(
        "React with heart", comment: "Quick reaction button in the story viewer.")),
    QuickReaction(
      emoji: "😂",
      accessibilityLabel: LocalizedStringResource(
        "React with laugh", comment: "Quick reaction button in the story viewer.")),
    QuickReaction(
      emoji: "🔥",
      accessibilityLabel: LocalizedStringResource(
        "React with fire", comment: "Quick reaction button in the story viewer.")),
    QuickReaction(
      emoji: "👏",
      accessibilityLabel: LocalizedStringResource(
        "React with clap", comment: "Quick reaction button in the story viewer."))
  ]

  /// Relative age label for a story (e.g. "2h ago" or "just now").
  static func relativeTime(createdAt: Date?, now: Date?) -> String? {
    guard let createdAt, let now else { return nil }
    let elapsed = max(0, now.timeIntervalSince(createdAt))
    if elapsed < 60 {
      return String(localized: "just now", comment: "Relative time for a story posted less than a minute ago.")
    }
    let duration = Duration.seconds(elapsed).formatted(
      .units(allowed: [.hours, .minutes], width: .narrow, maximumUnitCount: 1))
    return String(
      localized: "\(duration) ago", comment: "Relative time since a story was posted — %@ is a short duration.")
  }

  /// Formats a text reply referencing the Circle name and relative story time.
  static func replyMessage(body: String, circleName: String, createdAt: Date?, now: Date?) -> String? {
    let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    if let relative = relativeTime(createdAt: createdAt, now: now) {
      return String(
        localized: "Replied to your story in \(circleName) (\(relative)): \(trimmed)",
        comment: "Encrypted DM text when replying to a Circle Story with Circle name, relative time, and reply body.")
    }
    return String(
      localized: "Replied to your story in \(circleName): \(trimmed)",
      comment: "Encrypted DM text when replying to a Circle Story with Circle name and reply body.")
  }

  /// Formats a quick emoji reaction referencing the Circle name and relative story time.
  static func reactionMessage(emoji: String, circleName: String, createdAt: Date?, now: Date?) -> String {
    if let relative = relativeTime(createdAt: createdAt, now: now) {
      return String(
        localized: "Reacted \(emoji) to your story in \(circleName) (\(relative))",
        comment: "Encrypted DM text when sending a quick reaction to a Circle Story with Circle name and relative time."
      )
    }
    return String(
      localized: "Reacted \(emoji) to your story in \(circleName)",
      comment: "Encrypted DM text when sending a quick reaction to a Circle Story with Circle name.")
  }
}

/// Slim dark bottom bar for sending private encrypted replies and quick reactions
/// to another Circle member's story.
struct CircleStoryReplyBar: View {
  let story: CircleStory
  let serverNow: Date?
  @FocusState.Binding var isFocused: Bool

  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  private var replies: CircleStoryReplyModel { appState.circleStoryReplies }

  private var draft: Binding<String> {
    let replies = replies
    let storyID = story.id
    return Binding(
      get: { replies.draft(for: storyID) },
      set: { replies.setDraft($0, for: storyID) })
  }

  var body: some View {
    VStack(spacing: Space.sm) {
      if let missedNotice = replies.missedNotice {
        CatbirdNotice(tone: .warning, message: Text(missedNotice), onDismiss: { replies.dismissMissedNotice() })
          .accessibilityIdentifier("circles.story.reply.missed")
      }
      if let errorNotice = replies.errorNotice(for: story.id) {
        CatbirdNotice(tone: .warning, message: Text(errorNotice), onDismiss: { replies.dismissError(for: story.id) })
      } else if let confirmation = replies.confirmation(for: story.id) {
        Text(verbatim: confirmation)
          .appFont(AppTextRole.caption.weight(.medium))
          .foregroundStyle(theme.text(.secondary))
          .accessibilityIdentifier("circles.story.reply.confirmation")
      }

      HStack(spacing: Space.md) {
        TextField(
          text: draft,
          prompt: Text("Reply privately…", comment: "Placeholder in the story viewer's private reply field.")
            .foregroundStyle(theme.text(.tertiary))
        ) {
          Text("Reply privately", comment: "Accessibility label for the story viewer's private reply field.")
        }
        .appFont(AppTextRole.body)
        .foregroundStyle(theme.text(.primary))
        .textFieldStyle(.plain)
        .submitLabel(.send)
        .focused($isFocused)
        .disabled(replies.isSending(story.id))
        .onSubmit { sendTextReply() }
        .padding(.horizontal, Space.lg)
        .frame(minHeight: ControlHeight.minHitTarget)
        .background(theme.surface(.elevated), in: Radius.capsule)
        .overlay(
          Radius.capsule
            .strokeBorder(isFocused ? theme.border(.prominent) : theme.border(.subtle), lineWidth: 1)
        )
        .accessibilityIdentifier("circles.story.reply.field")

        if replies.hasDraft(for: story.id) {
          CatbirdIconButton(systemImage: "arrow.up", label: "Send reply", size: .sm, style: .primary) {
            sendTextReply()
          }
          .disabled(replies.isSending(story.id))
          .accessibilityIdentifier("circles.story.reply.send")
        } else {
          HStack(spacing: Space.xs) {
            ForEach(CircleStoryReplyFormatter.quickReactions) { reaction in
              Button {
                sendReaction(reaction.emoji)
              } label: {
                Text(verbatim: reaction.emoji)
                  .appFont(AppTextRole.title3)
                  .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget)
                  .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .disabled(replies.isSending(story.id))
              .accessibilityLabel(Text(reaction.accessibilityLabel))
              .accessibilityIdentifier("circles.story.reaction.\(reaction.emoji)")
            }
          }
        }
      }
    }
    .padding(.horizontal, Space.screenMargin)
    .onAppear { replies.appeared(storyID: story.id) }
    .onDisappear { replies.disappeared(storyID: story.id) }
  }

  private func sendTextReply() {
    isFocused = false
    let reduceMotion = reduceMotion
    replies.sendTextReply(
      for: story,
      serverNow: serverNow,
      sender: makeSender(),
      onDelivered: { CatbirdFeedback.play(.messageSent) },
      animate: { intent, changes in Motion.withAnimation(intent, reduceMotion: reduceMotion, changes) }
    )
  }

  private func sendReaction(_ emoji: String) {
    isFocused = false
    let reduceMotion = reduceMotion
    replies.sendReaction(
      emoji,
      for: story,
      serverNow: serverNow,
      sender: makeSender(),
      onDelivered: { CatbirdFeedback.play(.messageSent) },
      animate: { intent, changes in Motion.withAnimation(intent, reduceMotion: reduceMotion, changes) }
    )
  }

  private func makeSender() -> CircleStoryReplySender {
    let appState = appState
    let sequencerDID = appState.defaultMLSSequencerDID
    return { recipientDID, text in
      guard let coordinator = await appState.getOrOpenMLSCoordinator() else {
        let notice =
          appState.spacesEligibility.flatMap { $0.eligible ? nil : $0.userMessage }
          ?? String(
            localized: "Encrypted chat isn’t ready on this device yet.",
            comment: "Error when encrypted chat is unavailable while replying to a Circle Story.")
        return CircleStoryReplyDelivery(delivered: false, notice: notice)
      }
      do {
        let outcome = try await MLSDirectChatStart.start(
          coordinator: coordinator,
          sequencerDID: sequencerDID,
          recipientDID: recipientDID,
          text: text
        )
        if outcome.delivery.delivered, appState.isCatbirdAccountRestricted {
          appState.isCatbirdAccountRestricted = false
        }
        return CircleStoryReplyDelivery(delivered: outcome.delivery.delivered, notice: outcome.delivery.notice)
      } catch {
        if CatbirdModeration.isAccountRestricted(error) {
          appState.isCatbirdAccountRestricted = true
        }
        throw error
      }
    }
  }
}
