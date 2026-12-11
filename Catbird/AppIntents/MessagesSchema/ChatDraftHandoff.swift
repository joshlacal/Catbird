//
//  ChatDraftHandoff.swift
//  Catbird
//
//  Carries a chat draft from an App Intent (Siri / Shortcuts) into the chat
//  composer. Drafts remain unclaimed until the route is accepted by the
//  intended account and scene. A composer inspects a draft before claiming
//  that exact token, so an unavailable target does not discard its text.
//  A draft for an encrypted (MLS) conversation is also kept across launches,
//  in the Keychain only (see `ChatDraftVault`), until its conversation claims
//  it, it expires, or the account's local chat data is wiped.
//

import CatbirdMLSCore
import Foundation

struct PendingChatDraft: Codable, Sendable, Equatable {
  let id: UUID
  let accountDID: String
  /// Captured scene when staged; the exact receiving scene after binding.
  let sceneID: UUID?
  /// `nil` lets the user choose a conversation within the bound scene.
  let conversationID: String?
  let text: String

  init(
    id: UUID = UUID(),
    accountDID: String,
    sceneID: UUID? = nil,
    conversationID: String?,
    text: String
  ) {
    self.id = id
    self.accountDID = accountDID
    self.sceneID = sceneID
    self.conversationID = conversationID
    self.text = text
  }
}

extension PendingChatDraft {
  /// A draft for the MLS handoff, which scopes it to the account passed to
  /// `ChatDraftHandoff.storeDurably`. It cannot bind to a scene.
  init(conversationID: String?, text: String) {
    self.init(accountDID: "", conversationID: conversationID, text: text)
  }
}

/// An MLS draft held in memory; the account stored beside it scopes it.
private struct MLSChatDraft: Sendable, Equatable {
  let conversationID: String?
  let text: String
}

@MainActor
final class ChatDraftHandoff {
  static let shared = ChatDraftHandoff()

  /// Posted only after a route has bound a draft to its receiving scene, or
  /// after an MLS draft is stored for the signed-in account. Observers must
  /// still match the scene, account, conversation, and token.
  static let didStoreDraft = Notification.Name("ChatDraftHandoff.didStoreDraft")

  private struct Entry {
    let staged: PendingChatDraft
    var bound: PendingChatDraft?
    var isPublished = false
    var deliveryInvalidated = false
  }

  typealias Publication = @MainActor @Sendable () -> Void
  typealias PublicationScheduler = @MainActor (@escaping Publication) -> Void
  private var entries: [UUID: Entry] = [:]
  private var order: [UUID] = []
  private var consumedDrafts: [UUID: PendingChatDraft] = [:]
  private let schedulePublication: PublicationScheduler
  private let vault: ChatDraftVault
  private let currentAccountDID: @MainActor () -> String?

  init(
    schedulePublication: @escaping PublicationScheduler = { publication in
      Task { @MainActor in publication() }
    },
    vault: ChatDraftVault = ChatDraftVault(),
    currentAccountDID: @escaping @MainActor () -> String? = {
      AppStateManager.shared.lifecycle.userDID
    }
  ) {
    self.schedulePublication = schedulePublication
    self.vault = vault
    self.currentAccountDID = currentAccountDID
  }

  /// Staging never makes a draft consumable, even when its scene is known.
  /// Repeated storage of the same token is idempotent; different text or scope
  /// cannot replace an existing handoff.
  @discardableResult
  func store(_ draft: PendingChatDraft) -> Bool {
    guard consumedDrafts[draft.id] == nil else { return false }
    if let existing = entries[draft.id] {
      return existing.staged == draft
    }
    entries[draft.id] = Entry(staged: draft)
    order.append(draft.id)
    if draft.accountDID.isEmpty && draft.sceneID == nil {
      pendingMLSAccountDID = currentAccountDID()
      pendingMLSDraft = MLSChatDraft(conversationID: draft.conversationID, text: draft.text)
      pendingMLSStoredAt = nil
    }
    return true
  }

  /// Called synchronously by the route's before-delivery callback. A captured
  /// scene may not change, and an unscoped draft may bind to only one scene.
  @discardableResult
  func bind(
    id: UUID,
    accountDID: String,
    sceneID: UUID,
    conversationID: String?
  ) -> PendingChatDraft? {
    guard var entry = entries[id], !entry.deliveryInvalidated,
      entry.staged.accountDID == accountDID,
      entry.staged.sceneID == nil || entry.staged.sceneID == sceneID,
      entry.staged.conversationID == nil || entry.staged.conversationID == conversationID
    else { return nil }

    if let bound = entry.bound {
      guard bound.sceneID == sceneID, bound.conversationID == conversationID else { return nil }
      return bound
    }

    let bound = PendingChatDraft(
      id: id,
      accountDID: accountDID,
      sceneID: sceneID,
      conversationID: conversationID,
      text: entry.staged.text
    )
    entry.bound = bound
    entries[id] = entry
    // Navigation's selection callbacks run synchronously after binding and may
    // invalidate this scene. Publish only after that delivery stack returns.
    schedulePublication { [weak self] in
      guard let self, var current = self.entries[id], !current.deliveryInvalidated,
        !current.isPublished, current.bound == bound
      else { return }
      current.isPublished = true
      self.entries[id] = current
      NotificationCenter.default.post(name: Self.didStoreDraft, object: self)
    }
    return bound
  }

  /// Returns the oldest eligible draft without removing it. An occupied or
  /// unavailable composer can leave the draft pending and try again later.
  func peek(sceneID: UUID, accountDID: String, conversationID: String) -> PendingChatDraft? {
    for id in order {
      guard let entry = entries[id], entry.isPublished,
        !entry.deliveryInvalidated, let draft = entry.bound,
        draft.sceneID == sceneID,
        draft.accountDID == accountDID,
        draft.conversationID == nil || draft.conversationID == conversationID
      else { continue }
      return draft
    }
    return nil
  }

  /// Claims only the draft the composer already inspected. A stale callback
  /// cannot consume a newer queued draft or a draft belonging to another view.
  func consume(
    sceneID: UUID,
    accountDID: String,
    conversationID: String,
    expectedID: UUID
  ) -> PendingChatDraft? {
    guard
      let draft = peek(
        sceneID: sceneID, accountDID: accountDID, conversationID: conversationID
      ), draft.id == expectedID
    else { return nil }
    entries.removeValue(forKey: expectedID)
    order.removeAll { $0 == expectedID }
    consumedDrafts[expectedID] = draft
    return draft
  }

  /// Account replacement or scene disconnection revokes delivery without
  /// deleting text. A replacement context cannot revive the original token.
  func invalidate(sceneID: UUID, accountDID: String) {
    for id in order {
      guard var entry = entries[id], entry.staged.accountDID == accountDID,
        entry.bound?.sceneID == sceneID || entry.staged.sceneID == sceneID
      else { continue }
      entry.deliveryInvalidated = true
      entries[id] = entry
    }
  }

  /// Inspection for explicit recovery; it does not grant delivery or remove
  /// anything. Recovery must create a new token with a newly chosen scene.
  func retainedDraft(id: UUID, accountDID: String) -> PendingChatDraft? {
    if let entry = entries[id], entry.staged.accountDID == accountDID {
      return entry.bound ?? entry.staged
    }
    guard let consumed = consumedDrafts[id], consumed.accountDID == accountDID else { return nil }
    return consumed
  }

  // MARK: - MLS conversations

  /// The latest MLS draft, held in memory so a visible conversation can apply
  /// it immediately. `storeDurably` also writes it to the Keychain.
  private var pendingMLSDraft: MLSChatDraft?
  private var pendingMLSAccountDID: String?
  /// When `storeDurably` set the in-memory draft, so `consumeDurably` drops
  /// it on the same schedule as the Keychain copy.
  private var pendingMLSStoredAt: Date?
  /// Accounts whose Keychain slot is known to be empty. Only this object
  /// writes drafts, so a conversation that opens with nothing waiting does
  /// not ask the Keychain again.
  private var accountsWithoutStoredDraft: Set<String> = []

  /// Returns the in-memory MLS draft text if it targets `conversationID` (or
  /// is a wildcard draft), clearing it so it is applied exactly once.
  func consume(for conversationID: String) -> String? {
    guard pendingMLSAccountDID == currentAccountDID(),
      let pending = pendingMLSDraft
    else { return nil }
    guard MLSConversationIdentityBoundary.isCanonicalStableID(conversationID) else {
      return nil
    }
    if let target = pending.conversationID,
      !MLSConversationIdentityBoundary.isCanonicalStableID(target)
    {
      return nil
    }
    guard pending.conversationID == nil || pending.conversationID == conversationID else {
      return nil
    }
    clearPendingMLSDraft()
    return pending.text
  }

  /// Keeps an MLS draft for `accountDID` until its conversation claims it,
  /// replacing any earlier one. The text goes to the Keychain (`ChatDraftVault`)
  /// and nowhere else on disk. The draft's own account and scene are not used:
  /// MLS conversation views claim drafts by account and conversation.
  func storeDurably(_ draft: PendingChatDraft, accountDID: String) throws {
    try vault.save(conversationID: draft.conversationID, text: draft.text, accountDID: accountDID)
    accountsWithoutStoredDraft.remove(ChatDraftVault.keychainAccount(for: accountDID))
    guard currentAccountDID() == accountDID else { return }
    pendingMLSAccountDID = accountDID
    pendingMLSDraft = MLSChatDraft(conversationID: draft.conversationID, text: draft.text)
    pendingMLSStoredAt = vault.now()
    NotificationCenter.default.post(name: Self.didStoreDraft, object: self)
  }

  /// Claims the draft waiting for `conversationID` under `accountDID`, which
  /// must be the signed-in account. A stored draft for another conversation is
  /// left where it is.
  func consumeDurably(for conversationID: String, accountDID: String) throws -> String? {
    guard MLSConversationIdentityBoundary.isCanonicalStableID(conversationID),
      currentAccountDID() == accountDID
    else { return nil }
    if let storedAt = pendingMLSStoredAt, !vault.isLive(storedAt: storedAt) {
      clearPendingMLSDraft()
    }
    let slot = ChatDraftVault.keychainAccount(for: accountDID)
    guard !accountsWithoutStoredDraft.contains(slot),
      let stored = try vault.load(accountDID: accountDID)
    else {
      accountsWithoutStoredDraft.insert(slot)
      return consume(for: conversationID)
    }
    guard stored.conversationID == nil || stored.conversationID == conversationID else {
      return nil
    }
    try vault.remove(accountDID: accountDID)
    accountsWithoutStoredDraft.insert(slot)
    clearPendingMLSDraft()
    return stored.text
  }

  // MARK: - Erasing stored MLS drafts

  /// Erases every MLS draft kept for `accountDID`: the Keychain item, any
  /// plaintext copy an older build left in defaults, and the in-memory copy.
  /// Runs wherever the account's local chat data is wiped (erasing chats at sign-out, account
  /// removal, account deletion), from any thread.
  nonisolated static func purgeStoredDrafts(accountDID: String) {
    ChatDraftVault().purge(accountDID: accountDID)
    Task { @MainActor in shared.forgetDraft(accountDID: accountDID) }
  }

  /// Housekeeping at launch and on each return to the foreground, off the main
  /// thread: removes the plaintext drafts older builds left in defaults, then
  /// deletes Keychain drafts that expired while the app was closed or suspended.
  nonisolated static func sweepStoredDraftsInBackground() {
    Task.detached(priority: .utility) {
      let vault = ChatDraftVault()
      vault.purgeLegacyPlaintext()
      let dead = vault.accountsWithDeadDrafts()
      guard !dead.isEmpty else { return }
      // Deleted on the main actor, where drafts are written, so a draft
      // stored since the scan above is re-read and kept.
      await MainActor.run { shared.discardDeadDrafts(accounts: dead) }
    }
  }

  func forgetDraft(accountDID: String) {
    guard pendingMLSAccountDID == accountDID else { return }
    clearPendingMLSDraft()
  }

  private func clearPendingMLSDraft() {
    pendingMLSDraft = nil
    pendingMLSAccountDID = nil
    pendingMLSStoredAt = nil
  }

  /// `ChatDraftVault.load` deletes a draft that has expired or cannot be read.
  func discardDeadDrafts(accounts: [String]) {
    for account in accounts {
      _ = try? vault.load(accountDID: account)
    }
  }
}
