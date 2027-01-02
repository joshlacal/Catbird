#if os(macOS)
  import Foundation
  import Petrel

  /// Represents a selectable item in the macOS unified sidebar.
  /// Functional items (search, notifications, chat, bookmarks, profile) are fixed at the top.
  /// Feed items are dynamic based on the user's pinned/saved feeds.
  enum SidebarItem: Hashable, Sendable {
    case search
    case notifications
    case chat
    case profile
    case bookmarks
    case feed(FetchType)

    /// Maps canonical cross-platform tab indices (`AppNavigationManager`) to macOS sidebar items.
    init?(tabIndex: Int) {
      switch tabIndex {
      case 0: self = .feed(.timeline)
      case 1: self = .search
      case 2: self = .notifications
      case 3: self = .profile
      case 4: self = .chat
      default: return nil
      }
    }

    /// Corresponding canonical `AppNavigationManager` tab index when this item maps to a shared tab.
    var tabIndex: Int? {
      switch self {
      case .feed(.timeline): return 0
      case .search: return 1
      case .notifications: return 2
      case .profile: return 3
      case .chat: return 4
      case .bookmarks, .feed: return nil
      }
    }

    /// SF Symbol name for sidebar row icon
    var systemImage: String {
      switch self {
      case .search: return "magnifyingglass"
      case .notifications: return "bell"
      case .chat: return "bubble.left.and.bubble.right"
      case .profile: return "person"
      case .bookmarks: return "bookmark"
      case .feed(let type):
        switch type {
        case .timeline: return "house"
        case .list: return "list.bullet"
        default: return "number"
        }
      }
    }

    /// Localized display label resource for sidebar row
    var localizedLabel: LocalizedStringResource {
      switch self {
      case .search: return LocalizedStringResource("Search", comment: "macOS sidebar item label for Search.")
      case .notifications:
        return LocalizedStringResource("Notifications", comment: "macOS sidebar item label for Notifications.")
      case .chat: return LocalizedStringResource("Chat", comment: "macOS sidebar item label for Chat.")
      case .profile: return LocalizedStringResource("Profile", comment: "macOS sidebar item label for Profile.")
      case .bookmarks: return LocalizedStringResource("Bookmarks", comment: "macOS sidebar item label for Bookmarks.")
      case .feed(let type):
        if case .timeline = type {
          return LocalizedStringResource("Timeline", comment: "macOS sidebar item label for Timeline.")
        }
        return LocalizedStringResource("Feed", comment: "macOS sidebar fallback item label for a feed.")
      }
    }

    /// Display label for sidebar row
    var label: String {
      String(localized: localizedLabel)
    }

    /// Human-readable title for a feed item that never leaks a raw `at://` URI into window chrome.
    static func resolvedFeedTitle(
      for fetchType: FetchType,
      cachedTitle: String? = nil
    ) -> String {
      if let cachedTitle, !cachedTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        return cachedTitle
      }
      switch fetchType {
      case .timeline:
        return String(localized: "Timeline", comment: "macOS window title for Timeline feed.")
      case .feed(let uri):
        if let cached = FetchType.lookupCachedGeneratorName(for: uri), !cached.isEmpty {
          return cached
        }
        if let recordKey = uri.recordKey, !recordKey.isEmpty {
          return recordKey
        }
        return String(localized: "Feed", comment: "Fallback macOS window title for a custom feed.")
      case .list(let uri):
        if let cached = FetchType.lookupCachedGeneratorName(for: uri), !cached.isEmpty {
          return cached
        }
        if let recordKey = uri.recordKey, !recordKey.isEmpty {
          return recordKey
        }
        return String(localized: "List", comment: "Fallback macOS window title for a list feed.")
      default:
        let raw = fetchType.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty || raw.contains("at://") {
          return String(localized: "Feed", comment: "Fallback macOS window title for a feed.")
        }
        return raw
      }
    }
  }
#endif
