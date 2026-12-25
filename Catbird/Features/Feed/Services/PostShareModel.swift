#if os(iOS)
  import Foundation
  import Observation

  /// What the share sheet tells the person after it has closed.
  enum PostShareAnnouncement {
    case sent(target: PostShareTarget, conversation: PostShareTarget.Route)
    /// Sending failed after the sheet was closed, so nothing on screen shows it.
    case failed(target: PostShareTarget, message: String, retry: @MainActor () -> Void)
  }

  /// A send that failed for a reason worth showing as written.
  struct PostShareSendError: LocalizedError, Equatable {
    let message: String
    var errorDescription: String? { message }
  }

  /// Encrypted shares that haven't been confirmed. A failed send may still have arrived, so sharing the
  /// same thing again soon repeats it exactly, even from a new sheet, and can't arrive twice.
  ///
  /// The chat library only recognizes a repeat when its text matches too, so the encoded message is kept with
  /// its ID. Encoding it again would pick up new like and reply counts, and the repeat would be refused.
  @MainActor
  final class EncryptedShareAttempts {
    struct Key: Hashable {
      // periphery:ignore - used by synthesized Hashable conformance.
      let scope: String
      // periphery:ignore - used by synthesized Hashable conformance.
      let conversationID: String
      // periphery:ignore - used by synthesized Hashable conformance.
      let note: String
    }

    struct Attempt {
      let messageID: String
      let body: String
      fileprivate let startedAt: ContinuousClock.Instant
    }

    /// Sharing the same thing again after this long is meant as a new message, not a retry.
    static let lifetime: Duration = .seconds(600)
    static let shared = EncryptedShareAttempts()

    private let now: () -> ContinuousClock.Instant
    private var attempts: [Key: Attempt] = [:]

    init(now: @escaping () -> ContinuousClock.Instant = { .now }) {
      self.now = now
    }

    func begin(_ key: Key, body: () -> String) -> (attempt: Attempt, isRetry: Bool) {
      let time = now()
      attempts = attempts.filter { $0.value.startedAt.duration(to: time) < Self.lifetime }
      if let attempt = attempts[key] { return (attempt, true) }
      let attempt = Attempt(messageID: UUID().uuidString.lowercased(), body: body(), startedAt: time)
      attempts[key] = attempt
      return (attempt, false)
    }

    /// The send was confirmed, so sharing the same thing again is a new message.
    func finish(_ key: Key) {
      attempts[key] = nil
    }
  }

  /// Picks one chat and sends the post there, without leaving the feed.
  ///
  /// The send belongs to this model, not to the sheet, so swiping the sheet away doesn't stop it.
  @MainActor
  @Observable
  final class PostShareModel {
    struct Services {
      var isOriginValid: @MainActor () -> Bool
      var isOnline: @MainActor () -> Bool
      /// Warms up a chat that was just picked, so Send is quick.
      var prepare: @MainActor (PostShareTarget) -> Void = { _ in }
      var sendBluesky: @MainActor (_ conversationID: String, _ note: String) async throws -> Void
      /// The post and note as an encrypted message.
      var encryptedBody: @MainActor (_ note: String) -> String
      /// On a retry, the same message ID and body let the chat library resend the first attempt instead of
      /// adding a second.
      var sendEncrypted: @MainActor (_ conversationID: String, _ messageID: String, _ body: String) async throws -> Void
      /// Finds or creates the Bluesky chat with someone.
      var resolvePerson: @MainActor (_ did: String) async throws -> String
      var failureMessage: @MainActor (Error) -> String
      var announce: @MainActor (PostShareAnnouncement) -> Void
      /// Catches an encrypted chat up before a retry, in case the first try failed because it was behind.
      var refreshEncrypted: @MainActor (_ conversationID: String) async -> Void = { _ in }
    }

    enum Phase: Equatable {
      case idle, sending, sent
      case failed(String)
    }

    private struct UnreadFailure {
      let time: ContinuousClock.Instant
      let target: PostShareTarget
      let message: String
    }

    static let maxNoteLength = ChatManager.maxMessageGraphemes

    /// A failure this close to the sheet closing can't have been read, so it is said again afterwards.
    private static let unreadWindow: Duration = .seconds(1)

    private let services: Services
    private let attempts: EncryptedShareAttempts
    /// The account and post being shared, which tell its attempts from others.
    private let attemptScope: String
    @ObservationIgnored private var sendTask: Task<Void, Never>?
    @ObservationIgnored private var resolvedChats: [String: String] = [:]
    @ObservationIgnored private var isSheetOpen = true
    @ObservationIgnored private var unreadFailure: UnreadFailure?

    private(set) var selected: PostShareTarget?
    private(set) var phase: Phase = .idle
    var note = ""

    init(services: Services, attempts: EncryptedShareAttempts? = nil, attemptScope: String = "") {
      self.services = services
      self.attempts = attempts ?? EncryptedShareAttempts()
      self.attemptScope = attemptScope
    }

    var isSending: Bool { phase == .sending }
    /// Characters over the limit, or 0.
    var excessCharacters: Int { max(0, trimmedNote.count - Self.maxNoteLength) }
    var canSend: Bool {
      selected?.isAvailable == true && phase != .sending && phase != .sent && excessCharacters == 0
    }

    private var trimmedNote: String { note.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// Selects a chat, or clears the selection when it is tapped again.
    func toggle(_ target: PostShareTarget) {
      guard target.isAvailable, phase != .sending, phase != .sent else { return }
      phase = .idle
      if selected?.id == target.id {
        selected = nil
      } else {
        selected = target
        services.prepare(target)
      }
    }

    func send() {
      guard canSend, let target = selected else { return }
      phase = .sending
      unreadFailure = nil
      let note = trimmedNote
      sendTask = Task {
        await deliver(to: target, note: note)
        sendTask = nil
      }
    }

    func sheetClosed() {
      guard isSheetOpen else { return }
      isSheetOpen = false
      guard let unread = unreadFailure, case .failed = phase, unread.time.duration(to: .now) < Self.unreadWindow,
        services.isOriginValid()
      else { return }
      announceFailure(to: unread.target, message: unread.message)
    }

    // periphery:ignore - PostShareModelTests waits for sends with it.
    /// Waits for a send in progress.
    func waitForSend() async {
      await sendTask?.value
    }

    // MARK: - Delivery

    private func deliver(to target: PostShareTarget, note: String) async {
      do {
        guard services.isOriginValid() else { throw ShareRecipientError.accountChanged }
        guard services.isOnline() else { throw Self.offlineError }
        let conversation = try await deliver(target.route, note: note)
        phase = .sent
        // The account or window that sent it is gone, so there is nowhere right to say so.
        guard services.isOriginValid() else { return }
        services.announce(.sent(target: target, conversation: conversation))
      } catch {
        let message = services.failureMessage(error)
        phase = .failed(message)
        guard !isSheetOpen else {
          unreadFailure = UnreadFailure(time: .now, target: target, message: message)
          return
        }
        guard services.isOriginValid() else { return }
        announceFailure(to: target, message: message)
      }
    }

    /// The message on screen keeps this model alive until it goes away, so Try Again still works without the sheet.
    private func announceFailure(to target: PostShareTarget, message: String) {
      services.announce(.failed(target: target, message: message) { self.send() })
    }

    private func deliver(_ route: PostShareTarget.Route, note: String) async throws -> PostShareTarget.Route {
      switch route {
      case .bluesky(let conversationID):
        try await services.sendBluesky(conversationID, note)
        return route
      case .encrypted(let conversationID):
        let key = EncryptedShareAttempts.Key(scope: attemptScope, conversationID: conversationID, note: note)
        let (attempt, isRetry) = attempts.begin(key) { services.encryptedBody(note) }
        if isRetry {
          await services.refreshEncrypted(conversationID)
          guard services.isOriginValid() else { throw ShareRecipientError.accountChanged }
        }
        try await services.sendEncrypted(conversationID, attempt.messageID, attempt.body)
        attempts.finish(key)
        return route
      case .person(let did):
        let conversationID: String
        if let known = resolvedChats[did] {
          conversationID = known
        } else {
          conversationID = try await services.resolvePerson(did)
          resolvedChats[did] = conversationID
        }
        guard services.isOriginValid() else { throw ShareRecipientError.accountChanged }
        try await services.sendBluesky(conversationID, note)
        return .bluesky(conversationID: conversationID)
      }
    }

    private static var offlineError: PostShareSendError {
      PostShareSendError(
        message: String(
          localized: "You’re offline, so this wasn’t sent. Try again when you’re connected.",
          comment: "Share sheet: error when sending a post to a chat without an internet connection"))
    }
  }
#endif
