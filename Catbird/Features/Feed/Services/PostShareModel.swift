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

  /// The message IDs of encrypted shares that haven't been confirmed. A failed send may still have
  /// arrived, so sharing the same thing again reuses its ID, even from a new sheet, and can't arrive twice.
  @MainActor
  final class EncryptedShareAttempts {
    struct Key: Hashable {
      let scope: String
      let conversationID: String
      let note: String
    }

    static let shared = EncryptedShareAttempts()

    private var messageIDs: [Key: String] = [:]

    init() {}

    func begin(_ key: Key) -> (messageID: String, isRetry: Bool) {
      if let id = messageIDs[key] { return (id, true) }
      let id = UUID().uuidString.lowercased()
      messageIDs[key] = id
      return (id, false)
    }

    /// The send was confirmed, so sharing the same thing again is a new message.
    func finish(_ key: Key) {
      messageIDs[key] = nil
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
      /// The same message ID on a retry lets the chat library resend the first attempt instead of adding a second.
      var sendEncrypted: @MainActor (_ conversationID: String, _ messageID: String, _ note: String) async throws -> Void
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

    static let maxNoteLength = ChatManager.maxMessageGraphemes

    /// A failure this close to the sheet closing can't have been read, so it is said again afterwards.
    private static let unreadFailure: Duration = .seconds(1)

    private let services: Services
    private let attempts: EncryptedShareAttempts
    /// The account and post being shared, which tell its attempts from others.
    private let attemptScope: String
    @ObservationIgnored private var sendTask: Task<Void, Never>?
    @ObservationIgnored private var resolvedChats: [String: String] = [:]
    @ObservationIgnored private var isSheetOpen = true
    @ObservationIgnored private var unreadFailure: (at: ContinuousClock.Instant, announcement: PostShareAnnouncement)?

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
      let note = trimmedNote
      sendTask = Task {
        await deliver(to: target, note: note)
        sendTask = nil
      }
    }

    func sheetClosed() {
      guard isSheetOpen else { return }
      isSheetOpen = false
      guard let unread = unreadFailure, case .failed = phase, unread.at.duration(to: .now) < Self.unreadFailure,
        services.isOriginValid()
      else { return }
      services.announce(unread.announcement)
    }

    /// Waits for a send in progress. For tests.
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
        let announcement = PostShareAnnouncement.failed(target: target, message: message) { self.send() }
        guard !isSheetOpen else {
          unreadFailure = (.now, announcement)
          return
        }
        guard services.isOriginValid() else { return }
        services.announce(announcement)
      }
    }

    private func deliver(_ route: PostShareTarget.Route, note: String) async throws -> PostShareTarget.Route {
      switch route {
      case .bluesky(let conversationID):
        try await services.sendBluesky(conversationID, note)
        return route
      case .encrypted(let conversationID):
        let key = EncryptedShareAttempts.Key(scope: attemptScope, conversationID: conversationID, note: note)
        let attempt = attempts.begin(key)
        if attempt.isRetry {
          await services.refreshEncrypted(conversationID)
          guard services.isOriginValid() else { throw ShareRecipientError.accountChanged }
        }
        try await services.sendEncrypted(conversationID, attempt.messageID, note)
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
