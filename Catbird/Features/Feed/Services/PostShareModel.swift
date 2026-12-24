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
    }

    enum Phase: Equatable {
      case idle, sending, sent
      case failed(String)
    }

    private struct EncryptedAttempt: Hashable {
      let conversationID: String
      let note: String
    }

    static let maxNoteLength = ChatManager.maxMessageGraphemes

    private let services: Services
    @ObservationIgnored private var sendTask: Task<Void, Never>?
    @ObservationIgnored private var resolvedChats: [String: String] = [:]
    @ObservationIgnored private var messageIDs: [EncryptedAttempt: String] = [:]
    @ObservationIgnored private var isSheetOpen = true

    private(set) var selected: PostShareTarget?
    private(set) var phase: Phase = .idle
    var note = ""

    init(services: Services) {
      self.services = services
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
      isSheetOpen = false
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
        guard !isSheetOpen, services.isOriginValid() else { return }
        services.announce(.failed(target: target, message: message) { self.send() })
      }
    }

    private func deliver(_ route: PostShareTarget.Route, note: String) async throws -> PostShareTarget.Route {
      switch route {
      case .bluesky(let conversationID):
        try await services.sendBluesky(conversationID, note)
        return route
      case .encrypted(let conversationID):
        let messageID = self.messageID(for: EncryptedAttempt(conversationID: conversationID, note: note))
        try await services.sendEncrypted(conversationID, messageID, note)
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

    private func messageID(for attempt: EncryptedAttempt) -> String {
      if let id = messageIDs[attempt] { return id }
      let id = UUID().uuidString.lowercased()
      messageIDs[attempt] = id
      return id
    }

    private static var offlineError: PostShareSendError {
      PostShareSendError(
        message: String(
          localized: "You’re offline, so this wasn’t sent. Try again when you’re connected.",
          comment: "Share sheet: error when sending a post to a chat without an internet connection"))
    }
  }
#endif
