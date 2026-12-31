import CatbirdMLSCore
import Foundation
import SwiftUI

// MARK: - Inbox Filter

/// Session-scoped filter for the unified chat inbox.
enum ChatInboxFilter: String, CaseIterable, Identifiable, Equatable, Sendable {
  case all
  case unread
  case encrypted
  case bluesky

  var id: String { rawValue }

  /// Filters available in the inline strip for the active account.
  /// When MLS is disabled, protocol chips (`Encrypted`, `Bluesky`) are hidden.
  static func availableFilters(mlsEnabled: Bool) -> [ChatInboxFilter] {
    mlsEnabled ? [.all, .unread, .encrypted, .bluesky] : [.all, .unread]
  }

  /// Whether this filter can receive additional results from Bluesky DM pagination.
  var paginatesBlueskyConversations: Bool {
    self != .encrypted
  }

  var title: LocalizedStringKey {
    switch self {
    case .all:
      return LocalizedStringKey("All")
    case .unread:
      return LocalizedStringKey("Unread")
    case .encrypted:
      return LocalizedStringKey("Encrypted")
    case .bluesky:
      return LocalizedStringKey("Bluesky")
    }
  }

  var emptyStateTitle: LocalizedStringResource {
    switch self {
    case .all:
      return LocalizedStringResource(
        "It’s Quiet in Here",
        comment: "Empty state title when the inbox has no conversations"
      )
    case .unread:
      return LocalizedStringResource(
        "All Caught Up",
        comment: "Empty state title when the Unread inbox filter has no matching conversations"
      )
    case .encrypted:
      return LocalizedStringResource(
        "No Encrypted Chats",
        comment: "Empty state title when the Encrypted inbox filter has no matching conversations"
      )
    case .bluesky:
      return LocalizedStringResource(
        "No Bluesky Chats",
        comment: "Empty state title when the Bluesky inbox filter has no matching conversations"
      )
    }
  }

  var emptyStateMessage: LocalizedStringResource {
    switch self {
    case .all:
      return LocalizedStringResource(
        "Start a chat and it will show up here.",
        comment: "Empty state message when the inbox has no conversations"
      )
    case .unread:
      return LocalizedStringResource(
        "You have no unread conversations right now.",
        comment: "Empty state message when the Unread inbox filter has no matching conversations"
      )
    case .encrypted:
      return LocalizedStringResource(
        "Encrypted conversations will appear here.",
        comment: "Empty state message when the Encrypted inbox filter has no matching conversations"
      )
    case .bluesky:
      return LocalizedStringResource(
        "Bluesky direct messages will appear here.",
        comment: "Empty state message when the Bluesky inbox filter has no matching conversations"
      )
    }
  }

  #if os(macOS)
    var emptyStateSystemImage: String {
      switch self {
      case .all:
        return "bubble.left.and.bubble.right"
      case .unread:
        return "envelope.open"
      case .encrypted:
        return "lock.shield"
      case .bluesky:
        return "bubble.left.and.text.bubble.right"
      }
    }
  #endif
}

// MARK: - Pin Result

/// Outcome of attempting to pin or unpin a conversation in the local triage store.
enum ChatInboxPinResult: Equatable, Sendable {
  case pinned
  case unpinned
  case limitReached(max: Int)
}

// MARK: - Local Triage Store

/// Per-account local triage persistence backed by App Group `UserDefaults`,
/// following the `MLSConversationMuteStore` pattern. Stores ordered pinned
/// conversation IDs (capped at `maxPinnedCount`) and manually marked-unread
/// conversation IDs without any server or XRPC dependency.
enum ChatInboxTriageStore {
  static let maxPinnedCount = 9
  static let didChangeNotification = Notification.Name("ChatInboxTriageStateDidChange")

  static var defaults: UserDefaults {
    UserDefaults(suiteName: MLSAppGroupStorage.appGroupIdentifier) ?? .standard
  }

  static func pinnedKey(accountDID: String) -> String {
    "chat.inbox.pinned.\(accountDID.lowercased())"
  }

  static func manualUnreadKey(accountDID: String) -> String {
    "chat.inbox.manualUnread.\(accountDID.lowercased())"
  }

  // MARK: - Pinned Conversations

  static func pinnedIDs(
    accountDID: String,
    in defaults: UserDefaults = Self.defaults
  ) -> [String] {
    guard !accountDID.isEmpty else { return [] }
    let stored = defaults.stringArray(forKey: pinnedKey(accountDID: accountDID)) ?? []
    var seen: Set<String> = []
    var unique: [String] = []
    unique.reserveCapacity(min(stored.count, maxPinnedCount))
    for id in stored where !id.isEmpty && seen.insert(id).inserted {
      unique.append(id)
      if unique.count == maxPinnedCount {
        break
      }
    }
    return unique
  }

  static func isPinned(
    accountDID: String,
    conversationID: String,
    in defaults: UserDefaults = Self.defaults
  ) -> Bool {
    pinnedIDs(accountDID: accountDID, in: defaults).contains(conversationID)
  }

  @discardableResult
  static func pin(
    accountDID: String,
    conversationID: String,
    in defaults: UserDefaults = Self.defaults
  ) -> ChatInboxPinResult {
    guard !accountDID.isEmpty, !conversationID.isEmpty else {
      return .limitReached(max: maxPinnedCount)
    }
    var current = pinnedIDs(accountDID: accountDID, in: defaults)
    if current.contains(conversationID) {
      return .pinned
    }
    guard current.count < maxPinnedCount else {
      return .limitReached(max: maxPinnedCount)
    }
    current.append(conversationID)
    defaults.set(current, forKey: pinnedKey(accountDID: accountDID))
    postChangeNotification(accountDID: accountDID)
    return .pinned
  }

  static func unpin(
    accountDID: String,
    conversationID: String,
    in defaults: UserDefaults = Self.defaults
  ) {
    guard !accountDID.isEmpty, !conversationID.isEmpty else { return }
    var current = pinnedIDs(accountDID: accountDID, in: defaults)
    let originalCount = current.count
    current.removeAll { $0 == conversationID }
    guard current.count != originalCount else { return }
    if current.isEmpty {
      defaults.removeObject(forKey: pinnedKey(accountDID: accountDID))
    } else {
      defaults.set(current, forKey: pinnedKey(accountDID: accountDID))
    }
    postChangeNotification(accountDID: accountDID)
  }

  @discardableResult
  static func togglePin(
    accountDID: String,
    conversationID: String,
    in defaults: UserDefaults = Self.defaults
  ) -> ChatInboxPinResult {
    if isPinned(accountDID: accountDID, conversationID: conversationID, in: defaults) {
      unpin(accountDID: accountDID, conversationID: conversationID, in: defaults)
      return .unpinned
    }
    return pin(accountDID: accountDID, conversationID: conversationID, in: defaults)
  }

  // MARK: - Manual Unread State

  static func manualUnreadIDs(
    accountDID: String,
    in defaults: UserDefaults = Self.defaults
  ) -> Set<String> {
    guard !accountDID.isEmpty else { return [] }
    let stored = defaults.stringArray(forKey: manualUnreadKey(accountDID: accountDID)) ?? []
    return Set(stored.filter { !$0.isEmpty })
  }

  static func isManuallyUnread(
    accountDID: String,
    conversationID: String,
    in defaults: UserDefaults = Self.defaults
  ) -> Bool {
    manualUnreadIDs(accountDID: accountDID, in: defaults).contains(conversationID)
  }

  static func setManuallyUnread(
    _ isUnread: Bool,
    accountDID: String,
    conversationID: String,
    in defaults: UserDefaults = Self.defaults
  ) {
    guard !accountDID.isEmpty, !conversationID.isEmpty else { return }
    var current = manualUnreadIDs(accountDID: accountDID, in: defaults)
    let changed: Bool
    if isUnread {
      changed = current.insert(conversationID).inserted
    } else {
      changed = current.remove(conversationID) != nil
    }
    guard changed else { return }
    if current.isEmpty {
      defaults.removeObject(forKey: manualUnreadKey(accountDID: accountDID))
    } else {
      defaults.set(Array(current).sorted(), forKey: manualUnreadKey(accountDID: accountDID))
    }
    postChangeNotification(accountDID: accountDID)
  }

  static func clearManualUnread(
    accountDID: String,
    conversationID: String,
    in defaults: UserDefaults = Self.defaults
  ) {
    setManuallyUnread(false, accountDID: accountDID, conversationID: conversationID, in: defaults)
  }

  static func clearAllManualUnread(
    accountDID: String,
    in defaults: UserDefaults = Self.defaults
  ) {
    guard !accountDID.isEmpty else { return }
    let key = manualUnreadKey(accountDID: accountDID)
    guard defaults.object(forKey: key) != nil else { return }
    defaults.removeObject(forKey: key)
    postChangeNotification(accountDID: accountDID)
  }

  /// Clears both pin and manual-unread state when a conversation is left or deleted.
  static func removeConversation(
    accountDID: String,
    conversationID: String,
    in defaults: UserDefaults = Self.defaults
  ) {
    unpin(accountDID: accountDID, conversationID: conversationID, in: defaults)
    clearManualUnread(accountDID: accountDID, conversationID: conversationID, in: defaults)
  }

  /// Removes all pinned and manual-unread state for an account on permanent removal.
  static func removeAll(
    accountDID: String,
    in defaults: UserDefaults = Self.defaults
  ) {
    guard !accountDID.isEmpty else { return }
    let pinnedStorageKey = pinnedKey(accountDID: accountDID)
    let manualUnreadStorageKey = manualUnreadKey(accountDID: accountDID)
    let hadPinned = defaults.object(forKey: pinnedStorageKey) != nil
    let hadManualUnread = defaults.object(forKey: manualUnreadStorageKey) != nil
    defaults.removeObject(forKey: pinnedStorageKey)
    defaults.removeObject(forKey: manualUnreadStorageKey)
    if hadPinned || hadManualUnread {
      postChangeNotification(accountDID: accountDID)
    }
  }

  private static func postChangeNotification(accountDID: String) {
    NotificationCenter.default.post(
      name: didChangeNotification,
      object: nil,
      userInfo: ["accountDID": accountDID.lowercased()]
    )
  }
}
