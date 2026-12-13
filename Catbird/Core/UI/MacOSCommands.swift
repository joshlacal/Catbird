//
//  MacOSCommands.swift
//  Catbird
//
//  Native macOS menu bar commands, focused-window action routing, and Settings route coordination.
//

#if os(macOS)
import AppKit
import Observation
import SwiftUI

// MARK: - Refresh Notification & Window Scoping

extension Notification.Name {
  /// Posted when the user invokes View → Refresh (`⌘R`) or the macOS toolbar refresh button.
  /// Always carries `MacOSRefreshScope.sceneIDUserInfoKey` so only the active window refreshes.
  static let macOSRefreshActiveContent = Notification.Name("blue.catbird.macOSRefreshActiveContent")
}

/// Scopes macOS refresh notifications to the originating `SceneNavigationContext.sceneID`
/// so invoking Refresh in one window never reloads feeds, threads, or chats in other windows.
enum MacOSRefreshScope {
  static let sceneIDUserInfoKey = "sceneID"

  static func postRefresh(for sceneID: UUID) {
    NotificationCenter.default.post(
      name: .macOSRefreshActiveContent,
      object: nil,
      userInfo: [sceneIDUserInfoKey: sceneID]
    )
  }

  static func matches(_ notification: Notification, sceneID: UUID?) -> Bool {
    guard let sceneID,
          let targetSceneID = notification.userInfo?[sceneIDUserInfoKey] as? UUID else {
      return false
    }
    return targetSceneID == sceneID
  }
}

// MARK: - Focused Window Actions

/// Actions published by the active macOS main window so menu bar commands work cleanly
/// without hidden zero-size shortcut buttons.
struct MacOSWindowActions {
  let selectItem: @MainActor (SidebarItem) -> Void
  let navigateBack: @MainActor () -> Void
  let canNavigateBack: Bool
  let refreshActiveView: @MainActor () -> Void
  let newConversation: @MainActor () -> Void
  let openAccountSwitcher: @MainActor () -> Void
  let toggleAskCatbird: @MainActor () -> Void
  let canUseAskCatbird: Bool
}

extension FocusedValues {
  @Entry var macOSWindowActions: MacOSWindowActions?
}

// MARK: - Settings Window Route Coordinator

/// Coordinates deep-linked `SettingsRoute` navigation into the singleton macOS Settings window.
@MainActor
@Observable
final class MacOSSettingsRouteCoordinator {
  static let shared = MacOSSettingsRouteCoordinator()

  var pendingTarget: SettingsTarget?

  func request(_ route: SettingsRoute) {
    pendingTarget = route.target
  }

  func consumeTarget() -> SettingsTarget? {
    let target = pendingTarget
    pendingTarget = nil
    return target
  }
}

// MARK: - macOS Menu Bar Commands

struct MacOSAppCommands: Commands {
  let appStateManager: AppStateManager
  @Environment(\.openWindow) private var openWindow
  @FocusedValue(\.macOSWindowActions) private var windowActions

  /// Signed in and not behind App Lock: account windows and actions are available.
  private var isAuthenticated: Bool {
    appStateManager.lifecycle.isAuthenticated
      && !appStateManager.appLock.shouldWithholdContent(for: appStateManager.lifecycle)
  }

  var body: some Commands {
    // Wire the standard macOS App Menu → Settings… (`⌘,`) to the Settings window.
    CommandGroup(replacing: .appSettings) {
      Button {
        openWindow(id: "settings")
      } label: {
        Text("Settings…", comment: "macOS app menu item to open Settings.")
      }
      .keyboardShortcut(",", modifiers: .command)
      .disabled(!isAuthenticated)
    }

    CommandGroup(after: .appSettings) {
      Button {
        MacOSSettingsRouteCoordinator.shared.request(.support)
        openWindow(id: "settings")
      } label: {
        Text("Support Catbird…", comment: "macOS app menu item to open Support Catbird in Settings.")
      }
      .disabled(!isAuthenticated)
    }

    // File → New Window / New Post / New Conversation / Switch Account
    CommandGroup(replacing: .newItem) {
      Button {
        openWindow(id: "main")
      } label: {
        Text("New Window", comment: "macOS File menu item to open a new main Catbird window.")
      }
      .keyboardShortcut("n", modifiers: .command)

      Button {
        openWindow(id: "compose")
      } label: {
        Text("New Post", comment: "macOS File menu item to compose a new post.")
      }
      .keyboardShortcut("n", modifiers: [.command, .option])
      .disabled(!isAuthenticated)

      Button {
        windowActions?.newConversation()
      } label: {
        Text("New Conversation…", comment: "macOS File menu item to start a new chat conversation.")
      }
      .keyboardShortcut("n", modifiers: [.command, .shift])
      .disabled(!isAuthenticated || windowActions == nil)

      Divider()

      Button {
        windowActions?.openAccountSwitcher()
      } label: {
        Text("Switch Account…", comment: "macOS File menu item to switch Bluesky accounts.")
      }
      .keyboardShortcut("a", modifiers: [.command, .shift])
      .disabled(!isAuthenticated || windowActions == nil)
    }

    // Navigate menu (matches sidebar order cleanly with Cmd+1..6, Cmd+F, Cmd+[)
    CommandMenu(Text("Navigate", comment: "macOS top-level menu for navigating sections.")) {
      Button {
        windowActions?.selectItem(.feed(.timeline))
      } label: {
        Text("Timeline", comment: "macOS Navigate menu item for Timeline.")
      }
      .keyboardShortcut("1", modifiers: .command)
      .disabled(!isAuthenticated || windowActions == nil)

      Button {
        windowActions?.selectItem(.search)
      } label: {
        Text("Search", comment: "macOS Navigate menu item for Search.")
      }
      .keyboardShortcut("2", modifiers: .command)
      .disabled(!isAuthenticated || windowActions == nil)

      Button {
        windowActions?.selectItem(.notifications)
      } label: {
        Text("Notifications", comment: "macOS Navigate menu item for Notifications.")
      }
      .keyboardShortcut("3", modifiers: .command)
      .disabled(!isAuthenticated || windowActions == nil)

      Button {
        windowActions?.selectItem(.chat)
      } label: {
        Text("Chat", comment: "macOS Navigate menu item for Chat.")
      }
      .keyboardShortcut("4", modifiers: .command)
      .disabled(!isAuthenticated || windowActions == nil)

      Button {
        windowActions?.selectItem(.profile)
      } label: {
        Text("Profile", comment: "macOS Navigate menu item for Profile.")
      }
      .keyboardShortcut("5", modifiers: .command)
      .disabled(!isAuthenticated || windowActions == nil)

      Button {
        windowActions?.selectItem(.bookmarks)
      } label: {
        Text("Bookmarks", comment: "macOS Navigate menu item for Bookmarks.")
      }
      .keyboardShortcut("6", modifiers: .command)
      .disabled(!isAuthenticated || windowActions == nil)

      Divider()

      Button {
        windowActions?.selectItem(.search)
      } label: {
        Text("Find in Search", comment: "macOS Navigate menu shortcut for Cmd+F search.")
      }
      .keyboardShortcut("f", modifiers: .command)
      .disabled(!isAuthenticated || windowActions == nil)

      Button {
        windowActions?.toggleAskCatbird()
      } label: {
        Text("Ask Catbird", comment: "macOS Navigate menu shortcut for Cmd+K Ask Catbird inspector.")
      }
      .keyboardShortcut("k", modifiers: .command)
      .disabled(!isAuthenticated || windowActions?.canUseAskCatbird != true)

      Button {
        windowActions?.navigateBack()
      } label: {
        Text("Back", comment: "macOS Navigate menu item to pop back one screen.")
      }
      .keyboardShortcut("[", modifiers: .command)
      .disabled(!isAuthenticated || windowActions?.canNavigateBack != true)
    }

    // View → Refresh & Sidebar toggle
    CommandGroup(after: .toolbar) {
      Button {
        windowActions?.refreshActiveView()
      } label: {
        Text("Refresh", comment: "macOS View menu item to refresh the current feed or view.")
      }
      .keyboardShortcut("r", modifiers: .command)
      .disabled(!isAuthenticated || windowActions == nil)

      Button {
        NSApp.keyWindow?.firstResponder?.tryToPerform(
          #selector(NSSplitViewController.toggleSidebar(_:)),
          with: nil
        )
      } label: {
        Text("Toggle Sidebar", comment: "macOS View menu item to show or hide the sidebar.")
      }
      .keyboardShortcut("s", modifiers: [.command, .control])
      .disabled(!isAuthenticated)
    }
  }
}
#endif
