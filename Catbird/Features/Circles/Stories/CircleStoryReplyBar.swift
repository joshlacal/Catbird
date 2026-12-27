import CatbirdMLSCore
import OSLog
import Observation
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

/// Result of attempting to send an encrypted 1:1 story reply or reaction.
struct CircleStoryReplyDelivery: Sendable, Equatable {
  let delivered: Bool
  let notice: String?
}

/// Dispatches an encrypted 1:1 story reply or reaction to a verified recipient DID.
typealias CircleStoryReplySender =
  @MainActor @Sendable (
    _ recipientDID: String, _ text: String
  ) async throws -> CircleStoryReplyDelivery

/// State and dispatch logic for replying to a single Circle Story.
///
/// Tracks the active story ID so a failed or slow send never restores text or
/// surfaces an error on a different story after the viewer moves on.
@MainActor
@Observable
final class CircleStoryReplyModel {
  var draft = ""
  private(set) var isSending = false
  private(set) var confirmation: String?
  private(set) var errorNotice: String?

  @ObservationIgnored private var activeStoryID: String
  @ObservationIgnored private var activeSendToken: UUID?
  @ObservationIgnored private var sendTask: Task<Void, Never>?
  @ObservationIgnored private var confirmationTask: Task<Void, Never>?

  init(storyID: String) {
    self.activeStoryID = storyID
  }

  var hasDraft: Bool {
    !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  /// Keeps the viewer paused while a send is in flight, a draft is present, or an error is visible.
  var holdsPlayback: Bool {
    isSending || hasDraft || errorNotice != nil
  }

  func select(storyID: String) {
    guard activeStoryID != storyID else { return }
    activeStoryID = storyID
    activeSendToken = nil
    draft = ""
    isSending = false
    errorNotice = nil
    confirmation = nil
    confirmationTask?.cancel()
  }

  func detach() {
    activeStoryID = ""
    activeSendToken = nil
    confirmationTask?.cancel()
  }

  func dismissError() {
    errorNotice = nil
  }

  func sendTextReply(
    for story: CircleStory,
    serverNow: Date?,
    sender: @escaping CircleStoryReplySender,
    onDelivered: @escaping @MainActor () -> Void = {},
    animate: @escaping @MainActor (@escaping () -> Void) -> Void = { $0() }
  ) {
    let createdAt = CircleStoryRecord.date(story.createdAt)
    guard
      let text = CircleStoryReplyFormatter.replyMessage(
        body: draft, circleName: story.circle.name, createdAt: createdAt, now: serverNow)
    else { return }
    let sentText = draft
    draft = ""
    dispatch(
      story: story,
      text: text,
      confirmationMessage: String(
        localized: "Sent privately", comment: "Brief confirmation after sending a private story reply."),
      restoreOnFailure: sentText,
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
    animate: @escaping @MainActor (@escaping () -> Void) -> Void = { $0() }
  ) {
    let createdAt = CircleStoryRecord.date(story.createdAt)
    let text = CircleStoryReplyFormatter.reactionMessage(
      emoji: emoji, circleName: story.circle.name, createdAt: createdAt, now: serverNow)
    dispatch(
      story: story,
      text: text,
      confirmationMessage: String(
        localized: "Sent \(emoji) privately",
        comment: "Brief confirmation after sending a quick emoji reaction to a story — %@ is the emoji."),
      restoreOnFailure: nil,
      sender: sender,
      onDelivered: onDelivered,
      animate: animate
    )
  }

  // periphery:ignore - for tests: returns once the active reply send has finished.
  func settle() async {
    await sendTask?.value
  }

  private func dispatch(
    story: CircleStory,
    text: String,
    confirmationMessage: String,
    restoreOnFailure: String?,
    sender: @escaping CircleStoryReplySender,
    onDelivered: @escaping @MainActor () -> Void,
    animate: @escaping @MainActor (@escaping () -> Void) -> Void
  ) {
    guard !isSending else { return }
    let storyID = story.id
    let token = UUID()
    activeStoryID = storyID
    activeSendToken = token
    isSending = true
    errorNotice = nil
    let recipientDID = story.circle.owner.didString()
    sendTask = Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        let delivery = try await sender(recipientDID, text)
        guard !Task.isCancelled, self.activeStoryID == storyID, self.activeSendToken == token else { return }
        self.isSending = false
        if delivery.delivered {
          onDelivered()
          self.showConfirmation(confirmationMessage, animate: animate)
        } else if let notice = delivery.notice {
          if let restoreOnFailure, self.draft.isEmpty { self.draft = restoreOnFailure }
          self.errorNotice = notice
        }
      } catch {
        guard !Task.isCancelled, self.activeStoryID == storyID, self.activeSendToken == token else { return }
        self.isSending = false
        storyReplyLogger.error("Story private reply failed: \(error.localizedDescription, privacy: .public)")
        if let restoreOnFailure, self.draft.isEmpty { self.draft = restoreOnFailure }
        self.errorNotice = UserFacingError.message(
          for: error,
          action: String(localized: "send your reply", comment: "Action phrase when replying to a Circle Story fails."))
      }
    }
  }

  private func showConfirmation(_ message: String, animate: @escaping @MainActor (@escaping () -> Void) -> Void) {
    confirmationTask?.cancel()
    animate { self.confirmation = message }
    confirmationTask = Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(1800))
      guard let self, !Task.isCancelled else { return }
      animate { self.confirmation = nil }
    }
  }
}

/// Slim dark bottom bar for sending private encrypted replies and quick reactions
/// to another Circle member's story.
struct CircleStoryReplyBar: View {
  let story: CircleStory
  let serverNow: Date?
  @FocusState.Binding var isFocused: Bool
  @Binding var isHoldingPlayback: Bool

  @Environment(AppState.self) private var appState
  @Environment(\.catbirdTheme) private var theme
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var replyModel: CircleStoryReplyModel

  init(
    story: CircleStory,
    serverNow: Date?,
    isFocused: FocusState<Bool>.Binding,
    isHoldingPlayback: Binding<Bool>
  ) {
    self.story = story
    self.serverNow = serverNow
    self._isFocused = isFocused
    self._isHoldingPlayback = isHoldingPlayback
    self._replyModel = State(initialValue: CircleStoryReplyModel(storyID: story.id))
  }

  var body: some View {
    VStack(spacing: Space.sm) {
      if let errorNotice = replyModel.errorNotice {
        CatbirdNotice(tone: .warning, message: Text(errorNotice), onDismiss: { replyModel.dismissError() })
      } else if let confirmation = replyModel.confirmation {
        Text(verbatim: confirmation)
          .appFont(AppTextRole.caption.weight(.medium))
          .foregroundStyle(theme.text(.secondary))
          .accessibilityIdentifier("circles.story.reply.confirmation")
      }

      HStack(spacing: Space.md) {
        TextField(
          text: $replyModel.draft,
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
        .disabled(replyModel.isSending)
        .onSubmit { sendTextReply() }
        .padding(.horizontal, Space.lg)
        .frame(minHeight: ControlHeight.minHitTarget)
        .background(theme.surface(.elevated), in: Radius.capsule)
        .overlay(
          Radius.capsule
            .strokeBorder(isFocused ? theme.border(.prominent) : theme.border(.subtle), lineWidth: 1)
        )
        .accessibilityIdentifier("circles.story.reply.field")

        if replyModel.hasDraft {
          CatbirdIconButton(systemImage: "arrow.up", label: "Send reply", size: .sm, style: .primary) {
            sendTextReply()
          }
          .disabled(replyModel.isSending)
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
              .disabled(replyModel.isSending)
              .accessibilityLabel(Text(reaction.accessibilityLabel))
              .accessibilityIdentifier("circles.story.reaction.\(reaction.emoji)")
            }
          }
        }
      }
    }
    .padding(.horizontal, Space.screenMargin)
    .onChange(of: replyModel.holdsPlayback, initial: true) { _, holds in
      isHoldingPlayback = holds
    }
    .onChange(of: story.id) { _, newID in
      replyModel.select(storyID: newID)
      isFocused = false
    }
    .onDisappear {
      isHoldingPlayback = false
      replyModel.detach()
    }
  }

  private func sendTextReply() {
    isFocused = false
    let reduceMotion = reduceMotion
    replyModel.sendTextReply(
      for: story,
      serverNow: serverNow,
      sender: makeSender(),
      onDelivered: { CatbirdFeedback.play(.messageSent) },
      animate: { changes in Motion.withAnimation(.instant, reduceMotion: reduceMotion, changes) }
    )
  }

  private func sendReaction(_ emoji: String) {
    isFocused = false
    let reduceMotion = reduceMotion
    replyModel.sendReaction(
      emoji,
      for: story,
      serverNow: serverNow,
      sender: makeSender(),
      onDelivered: { CatbirdFeedback.play(.messageSent) },
      animate: { changes in Motion.withAnimation(.instant, reduceMotion: reduceMotion, changes) }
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
      let outcome = try await MLSDirectChatStart.start(
        coordinator: coordinator,
        sequencerDID: sequencerDID,
        recipientDID: recipientDID,
        text: text
      )
      return CircleStoryReplyDelivery(delivered: outcome.delivery.delivered, notice: outcome.delivery.notice)
    }
  }
}
