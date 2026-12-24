#if os(macOS)
  import SwiftUI

  /// Keyboard order differs from the mobile tab order. The profile is the sidebar masthead.
  enum MacOSNavigationShortcut: Character, CaseIterable, Identifiable {
    case timeline = "1"
    case search = "2"
    case notifications = "3"
    case chat = "4"
    case profile = "5"
    case bookmarks = "6"

    var id: Character { rawValue }

    var item: SidebarItem {
      switch self {
      case .timeline: .feed(.timeline)
      case .search: .search
      case .notifications: .notifications
      case .chat: .chat
      case .profile: .profile
      case .bookmarks: .bookmarks
      }
    }

    var hintText: String {
      // Isolate LTR direction so RTL macOS windows render ⌘1 instead of 1⌘.
      "\u{2066}⌘\(rawValue)\u{2069}"
    }

    static let sidebarRows = allCases.filter { $0 != .profile }
  }

  struct MacOSNavigationRow: View {
    @Environment(AppState.self) private var appState
    let shortcut: MacOSNavigationShortcut
    let isSelected: Bool

    var body: some View {
      let item = shortcut.item
      let unread = unreadCount(for: shortcut)
      return HStack(spacing: Space.sm) {
        Label {
          Text(item.localizedLabel)
            .lineLimit(2)
            .layoutPriority(1)
        } icon: {
          Image(systemName: item.systemImage)
            .symbolVariant(isSelected ? .fill : .none)
        }
        Spacer(minLength: Space.xs)
        if unread > 0 {
          CatbirdBadge(Text(unread, format: .number), tone: .danger)
        } else {
          MacOSShortcutHint(shortcut: shortcut)
        }
      }
      .frame(minHeight: ControlHeight.minHitTarget)
      .contentShape(Rectangle())
      .tag(item)
    }

    private func unreadCount(for shortcut: MacOSNavigationShortcut) -> Int {
      switch shortcut {
      case .notifications: appState.notificationManager.unreadCount
      case .chat: appState.totalMessagesUnreadCount
      default: 0
      }
    }
  }

  struct MacOSShortcutHint: View {
    @Environment(\.catbirdTheme) private var theme
    let shortcut: MacOSNavigationShortcut

    var body: some View {
      ViewThatFits(in: .horizontal) {
        Text(verbatim: shortcut.hintText)
          .appFont(AppTextRole.callout.monospaced())
          .foregroundStyle(theme.text(.secondary))
          .fixedSize()
        Color.clear.frame(width: 0, height: 0)
      }
      .environment(\.layoutDirection, .leftToRight)
      .accessibilityHidden(true)
    }
  }
#endif
