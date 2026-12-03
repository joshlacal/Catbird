import CatbirdMLSCore
import Foundation
import Observation

/// What the new one-to-one chat screen needs from the rest of the app. The live values read
/// `AppState`; fixtures and tests pass canned ones.
struct DirectChatDraftServices {
  /// The person's encrypted chat capability (`forceRefresh` reads their records afresh).
  var checkCapability: @MainActor (_ forceRefresh: Bool) async -> MLSChatCapability
  /// Whether this account can start an encrypted chat right now.
  var readiness: @MainActor () -> EncryptedChatSelfReadiness
  /// The existing conversation of `kind` with the person, if any. Reads only; never creates.
  var findExisting: @MainActor (ChatConversationKind) async -> String?
  /// Sends the first message as `kind`, creating the conversation.
  var send: @MainActor (ChatConversationKind, String) async -> DirectChatSendResult
  /// Keeps unsent text for an existing conversation so it is in its composer when it opens.
  var carryDraft: @MainActor (_ text: String, _ conversationID: String) -> Void
  /// Whether this device still waits for another of the account's devices to approve it;
  /// the delivery service refuses every new encrypted chat until then.
  var isDeviceAwaitingApproval: @MainActor () async -> Bool = { false }
  /// The screen is handing over to a conversation (a chat the person had hidden comes back
  /// only now, never from the background lookup).
  var willOpenExisting: @MainActor (ChatConversationKind, String) -> Void = { _, _ in }
}

/// The outcome of sending the first message of a new one-to-one chat.
enum DirectChatSendResult: Equatable, Sendable {
  /// The conversation exists now and has the message.
  case opened(conversationID: String)
  /// The conversation exists but the text was not delivered; `notice` says why and the chat
  /// can be opened from the screen.
  case waiting(conversationID: String, notice: String)
  /// Nothing was sent; `message` is a plain-language reason.
  case failed(message: String)
}

/// The new one-to-one chat screen: one person, a visible kind switch and a composer.
///
/// The kind defaults to encrypted when the person supports it and this account is ready,
/// otherwise to Bluesky DM. The person can change it until the first message is sent; the
/// typed text stays across a change. When the selected kind already has a conversation with
/// this person, the screen hands over to it and the text goes with it as that chat's draft.
@MainActor
@Observable
final class DirectChatDraftModel {
  /// What the screen should do next.
  enum Action: Equatable {
    case none
    case presentIntroduction
    case presentChatSettingsPointer
    case presentAccountNotEligible(String)
  }

  /// A conversation the screen hands over to.
  struct Handover: Equatable {
    let kind: ChatConversationKind
    let conversationID: String
  }

  private(set) var capability: MLSChatCapability?
  private(set) var readiness: EncryptedChatSelfReadiness
  /// This device is not yet approved for encrypted chat; encrypted cannot be sent.
  private(set) var isDeviceAwaitingApproval = false
  private(set) var isSending = false
  private(set) var errorMessage: String?
  /// A conversation that exists but is waiting on a request; offered from the notice.
  private(set) var waitingConversationID: String?
  /// Set once; the screen replaces itself with this conversation.
  private(set) var handover: Handover?
  var text: String {
    didSet { freezeDefaultIfTyping() }
  }

  @ObservationIgnored private let services: DirectChatDraftServices
  @ObservationIgnored private var existing: [ChatConversationKind: String] = [:]
  @ObservationIgnored private var lookedUp: Set<ChatConversationKind> = []
  @ObservationIgnored private var lookupTasks: [ChatConversationKind: Task<String?, Never>] = [:]
  @ObservationIgnored private var checkGeneration = 0
  private var userChoice: ChatConversationKind?
  private var frozenDefault: ChatConversationKind?

  /// `textKind` is the kind restored `text` was written under. Restored text keeps that kind
  /// until the person changes it, so text written for an encrypted chat never moves to a
  /// Bluesky DM on its own.
  init(text: String = "", textKind: ChatConversationKind? = nil, services: DirectChatDraftServices) {
    self.text = text
    self.services = services
    self.readiness = services.readiness()
    if let textKind, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      frozenDefault = textKind
    }
  }

  // MARK: - Kind

  var selectedKind: ChatConversationKind {
    userChoice ?? frozenDefault ?? (isDeviceAwaitingApproval
      ? .bluesky
      : DirectChatKindRule.defaultKind(readiness: readiness, capability: capability))
  }

  /// The selection is the person's or no longer waits on the capability check.
  var isSelectionSettled: Bool {
    userChoice != nil || frozenDefault != nil
      || DirectChatKindRule.isDefaultSettled(readiness: readiness, capability: capability)
  }

  var encryptedOption: DirectChatEncryptedOption {
    if readiness == .ready, isDeviceAwaitingApproval {
      return .unavailable(reason: ChatFailureMessage.pendingDeviceText)
    }
    return DirectChatKindRule.encryptedOption(readiness: readiness, capability: capability)
  }

  /// Encrypted cannot carry a message from a device still waiting for approval.
  private func isBlockedByApproval(_ kind: ChatConversationKind) -> Bool {
    kind == .encrypted && isDeviceAwaitingApproval
  }

  var canSend: Bool {
    handover == nil && !isBlockedByApproval(selectedKind) && DirectChatKindRule.canSend(
      kind: selectedKind, text: text, capability: capability, readiness: readiness, isSending: isSending)
  }

  /// The composer shows send as unavailable (whatever the text) while the selected kind
  /// cannot carry the first message or one is being sent.
  var isSendBlocked: Bool {
    isSending || handover != nil || isBlockedByApproval(selectedKind)
      || !DirectChatKindRule.isKindSendable(selectedKind, capability: capability, readiness: readiness)
  }

  /// The person tapped a side of the switch. Encrypted is selected only when it is available;
  /// otherwise the returned action explains or sets it up.
  func select(_ kind: ChatConversationKind) -> Action {
    guard !isSending, handover == nil else { return .none }
    if kind == .encrypted {
      switch encryptedOption {
      case .available: break
      case .checking, .unavailable: return .none
      case .needsSetup(.needsIntroduction): return .presentIntroduction
      case .needsSetup(.turnedOff): return .presentChatSettingsPointer
      case .needsSetup(.accountNotEligible(let message)): return .presentAccountNotEligible(message)
      case .needsSetup(.ready): break
      }
    }
    errorMessage = nil
    waitingConversationID = nil
    userChoice = kind
    handOverIfExisting()
    return .none
  }

  // MARK: - Loading

  /// Reads the person's capability and both kinds' existing conversations concurrently.
  func load() async {
    async let capability: Void = checkCapability(forceRefresh: false)
    async let bluesky: String? = lookUp(.bluesky)
    async let encrypted: String? = readiness == .ready ? lookUp(.encrypted) : nil
    async let approval: Void = checkDeviceApproval()
    _ = await (capability, bluesky, encrypted, approval)
  }

  /// Says before anything is written that this device cannot start an encrypted chat yet.
  private func checkDeviceApproval() async {
    guard readiness == .ready else { return }
    let awaiting = await services.isDeviceAwaitingApproval()
    guard !Task.isCancelled else { return }
    isDeviceAwaitingApproval = awaiting
  }

  /// Re-reads this account's readiness (after the introduction or a settings change).
  func refreshReadiness() async {
    let previous = readiness
    readiness = services.readiness()
    guard previous != .ready, readiness == .ready else { return }
    _ = await lookUp(.encrypted)
  }

  func retryCapability() async {
    await checkCapability(forceRefresh: true)
  }

  private func checkCapability(forceRefresh: Bool) async {
    checkGeneration += 1
    let generation = checkGeneration
    if forceRefresh { capability = nil }
    let result = await services.checkCapability(forceRefresh)
    guard generation == checkGeneration, !Task.isCancelled else { return }
    capability = result
    handOverIfExisting()
  }

  private func lookUp(_ kind: ChatConversationKind) async -> String? {
    if lookedUp.contains(kind) { return existing[kind] }
    let task = lookupTasks[kind] ?? Task { @MainActor [services] in await services.findExisting(kind) }
    lookupTasks[kind] = task
    let found = await task.value
    lookupTasks[kind] = nil
    guard !Task.isCancelled else { return nil }
    lookedUp.insert(kind)
    existing[kind] = found
    handOverIfExisting()
    return found
  }

  // MARK: - Sending

  /// Sends `message` (the composer has already cleared itself) as the selected kind.
  func send(_ message: String) async {
    let kind = selectedKind
    guard DirectChatKindRule.canSend(
      kind: kind, text: message, capability: capability, readiness: readiness, isSending: isSending),
      handover == nil, !isBlockedByApproval(kind)
    else { return }
    isSending = true
    errorMessage = nil
    waitingConversationID = nil
    text = ""
    defer { isSending = false }

    // An existing chat of this kind found while they were typing gets the text as its draft,
    // never a second conversation.
    if let existingID = await lookUp(kind) {
      guard handover == nil else { return }
      handOver(kind: kind, conversationID: existingID, carrying: Self.joined(message, typedSince: text))
      return
    }
    switch await services.send(kind, message) {
    case .opened(let conversationID):
      // Anything typed while the first message was on its way goes along as the draft.
      if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        services.carryDraft(text, conversationID)
      }
      handover = Handover(kind: kind, conversationID: conversationID)
    case .waiting(let conversationID, let notice):
      text = Self.joined(message, typedSince: text)
      errorMessage = notice
      waitingConversationID = conversationID
    case .failed(let reason):
      text = Self.joined(message, typedSince: text)
      errorMessage = reason
    }
  }

  /// The unsent message back in the field, followed by whatever was typed while it was sending.
  static func joined(_ message: String, typedSince typed: String) -> String {
    typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? message : message + "\n" + typed
  }

  // MARK: - Handover

  private func freezeDefaultIfTyping() {
    guard userChoice == nil, frozenDefault == nil,
          !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
    frozenDefault = selectedKind
  }

  private func handOverIfExisting() {
    guard handover == nil, !isSending, isSelectionSettled,
          let conversationID = existing[selectedKind] else { return }
    handOver(kind: selectedKind, conversationID: conversationID, carrying: text)
  }

  private func handOver(kind: ChatConversationKind, conversationID: String, carrying message: String) {
    services.willOpenExisting(kind, conversationID)
    if !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      services.carryDraft(message, conversationID)
    }
    handover = Handover(kind: kind, conversationID: conversationID)
  }
}
