import CatbirdMLSCore
import OSLog
import Petrel
import SwiftUI

private let storyReplyLogger = Logger(subsystem: "blue.catbird", category: "CircleStoryReply")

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
    return String(localized: "\(duration) ago", comment: "Relative time since a story was posted — %@ is a short duration.")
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
        comment: "Encrypted DM text when sending a quick reaction to a Circle Story with Circle name and relative time.")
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
  @State private var draft = ""
  @State private var isSending = false
  @State private var confirmation: String?
  @State private var errorNotice: String?
  @State private var confirmationTask: Task<Void, Never>?

  private var hasDraft: Bool {
    !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  var body: some View {
    VStack(spacing: Space.sm) {
      if let errorNotice {
        CatbirdNotice(tone: .warning, message: Text(errorNotice), onDismiss: { self.errorNotice = nil })
      } else if let confirmation {
        Text(verbatim: confirmation)
          .appFont(AppTextRole.caption.weight(.medium))
          .foregroundStyle(theme.text(.secondary))
          .accessibilityIdentifier("circles.story.reply.confirmation")
      }

      HStack(spacing: Space.md) {
        TextField(
          text: $draft,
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
        .disabled(isSending)
        .onSubmit { sendTextReply() }
        .padding(.horizontal, Space.lg)
        .frame(minHeight: ControlHeight.minHitTarget)
        .background(theme.surface(.elevated), in: Radius.capsule)
        .overlay(
          Radius.capsule
            .strokeBorder(isFocused ? theme.border(.prominent) : theme.border(.subtle), lineWidth: 1)
        )
        .accessibilityIdentifier("circles.story.reply.field")

        if hasDraft {
          CatbirdIconButton(systemImage: "arrow.up", label: "Send reply", size: .sm, style: .primary) {
            sendTextReply()
          }
          .disabled(isSending)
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
              .disabled(isSending)
              .accessibilityLabel(Text(reaction.accessibilityLabel))
              .accessibilityIdentifier("circles.story.reaction.\(reaction.emoji)")
            }
          }
        }
      }
    }
    .padding(.horizontal, Space.screenMargin)
    .onChange(of: story.id) {
      draft = ""
      isFocused = false
      errorNotice = nil
      confirmation = nil
      confirmationTask?.cancel()
    }
    .onDisappear {
      confirmationTask?.cancel()
    }
  }

  private func sendTextReply() {
    let createdAt = CircleStoryRecord.date(story.createdAt)
    guard
      let text = CircleStoryReplyFormatter.replyMessage(
        body: draft, circleName: story.circle.name, createdAt: createdAt, now: serverNow)
    else { return }
    let sentText = draft
    draft = ""
    isFocused = false
    dispatch(
      text: text,
      confirmationMessage: String(
        localized: "Sent privately", comment: "Brief confirmation after sending a private story reply."),
      restoreOnFailure: sentText
    )
  }

  private func sendReaction(_ emoji: String) {
    let createdAt = CircleStoryRecord.date(story.createdAt)
    let text = CircleStoryReplyFormatter.reactionMessage(
      emoji: emoji, circleName: story.circle.name, createdAt: createdAt, now: serverNow)
    isFocused = false
    dispatch(
      text: text,
      confirmationMessage: String(
        localized: "Sent \(emoji) privately",
        comment: "Brief confirmation after sending a quick emoji reaction to a story — %@ is the emoji."),
      restoreOnFailure: nil
    )
  }

  private func dispatch(text: String, confirmationMessage: String, restoreOnFailure: String?) {
    guard !isSending else { return }
    isSending = true
    errorNotice = nil
    let recipientDID = story.author.did.didString()
    let storyID = story.id
    Task { @MainActor in
      defer { isSending = false }
      guard let coordinator = await appState.getOrOpenMLSCoordinator() else {
        if let restoreOnFailure, story.id == storyID, draft.isEmpty { draft = restoreOnFailure }
        errorNotice =
          appState.spacesEligibility.flatMap { $0.eligible ? nil : $0.userMessage }
          ?? String(
            localized: "Encrypted chat isn’t ready on this device yet.",
            comment: "Error when encrypted chat is unavailable while replying to a Circle Story.")
        return
      }
      do {
        let outcome = try await MLSDirectChatStart.start(
          coordinator: coordinator,
          sequencerDID: appState.defaultMLSSequencerDID,
          recipientDID: recipientDID,
          text: text
        )
        guard story.id == storyID else { return }
        if outcome.delivery.delivered {
          CatbirdFeedback.play(.messageSent)
          showConfirmation(confirmationMessage)
        } else if let notice = outcome.delivery.notice {
          if let restoreOnFailure, draft.isEmpty { draft = restoreOnFailure }
          errorNotice = notice
        }
      } catch {
        storyReplyLogger.error("Story private reply failed: \(error.localizedDescription, privacy: .public)")
        guard story.id == storyID else { return }
        if let restoreOnFailure, draft.isEmpty { draft = restoreOnFailure }
        errorNotice = UserFacingError.message(
          for: error,
          action: String(localized: "send your reply", comment: "Action phrase when replying to a Circle Story fails."))
      }
    }
  }

  private func showConfirmation(_ message: String) {
    confirmationTask?.cancel()
    Motion.withAnimation(.standard, reduceMotion: reduceMotion) {
      confirmation = message
    }
    confirmationTask = Task { @MainActor in
      try? await Task.sleep(for: .milliseconds(1800))
      guard !Task.isCancelled else { return }
      Motion.withAnimation(.standard, reduceMotion: reduceMotion) {
        confirmation = nil
      }
    }
  }
}
