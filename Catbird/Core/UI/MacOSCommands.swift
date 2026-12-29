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

    enum Route {
      case search, notifications, activeContent
    }

    /// Search owns its result list. Broadcasting as well would refresh post results twice.
    /// A pushed destination always receives the normal window-scoped notification.
    static func route(for selection: SidebarItem?, hasDetail: Bool) -> Route {
      guard !hasDetail else { return .activeContent }
      switch selection {
      case .search: return .search
      case .notifications: return .notifications
      default: return .activeContent
      }
    }

    static func postRefresh(for sceneID: UUID) {
      NotificationCenter.default.post(
        name: .macOSRefreshActiveContent,
        object: nil,
        userInfo: [sceneIDUserInfoKey: sceneID]
      )
    }

    static func matches(_ notification: Notification, sceneID: UUID?) -> Bool {
      guard let sceneID,
        let targetSceneID = notification.userInfo?[sceneIDUserInfoKey] as? UUID
      else {
        return false
      }
      return targetSceneID == sceneID
    }
  }

  /// Coalesces macOS refresh triggers and drops notifications while a view is obscured
  /// (for example a root tab or parent thread covered by a pushed destination).
  struct MacOSRefreshGate: Sendable {
    private(set) var isVisible = false
    private(set) var isRefreshing = false

    mutating func setVisible(_ visible: Bool) {
      isVisible = visible
    }

    mutating func beginNotificationRefresh(_ notification: Notification, sceneID: UUID?) -> Bool {
      guard isVisible, !isRefreshing, MacOSRefreshScope.matches(notification, sceneID: sceneID) else {
        return false
      }
      isRefreshing = true
      return true
    }

    mutating func beginManualRefresh() -> Bool {
      guard !isRefreshing else { return false }
      isRefreshing = true
      return true
    }

    mutating func endRefresh() {
      isRefreshing = false
    }
  }

  /// Share the same operation between native refresh and the focused window's toolbar.
  /// NavigationStack can retain an obscured root while a thread is visible.
  struct MacOSRefreshAction: ViewModifier {
    @Environment(SceneNavigationContext.self) private var scene: SceneNavigationContext?
    @State private var gate = MacOSRefreshGate()
    let includeRefreshable: Bool
    let refresh: @MainActor () async -> Void

    init(includeRefreshable: Bool = true, refresh: @escaping @MainActor () async -> Void) {
      self.includeRefreshable = includeRefreshable
      self.refresh = refresh
    }

    func body(content: Content) -> some View {
      content
        .onAppear { gate.setVisible(true) }
        .onDisappear { gate.setVisible(false) }
        .modifier(MacOSConditionalRefreshable(enabled: includeRefreshable, action: refreshManual))
        .onReceive(NotificationCenter.default.publisher(for: .macOSRefreshActiveContent)) { note in
          guard gate.beginNotificationRefresh(note, sceneID: scene?.sceneID) else { return }
          Task {
            defer { gate.endRefresh() }
            await refresh()
          }
        }
    }

    private func refreshManual() async {
      guard gate.beginManualRefresh() else { return }
      defer { gate.endRefresh() }
      await refresh()
    }
  }

  private struct MacOSConditionalRefreshable: ViewModifier {
    let enabled: Bool
    let action: @MainActor () async -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
      if enabled {
        content.refreshable { await action() }
      } else {
        content
      }
    }
  }

  // MARK: - Focused Window Actions

  /// Actions published by the active macOS main window so menu bar commands work cleanly
  /// without hidden zero-size shortcut buttons.
  struct MacOSWindowActions {
    let selectItem: @MainActor (SidebarItem) -> Void
    let findInSearch: @MainActor () -> Void
    let navigateBack: @MainActor () -> Void
    let canNavigateBack: Bool
    let refreshActiveView: @MainActor () -> Void
    let newConversation: @MainActor () -> Void
    let openDrafts: @MainActor () -> Void
    let openAccountSwitcher: @MainActor () -> Void
    let toggleAskCatbird: @MainActor () -> Void
    let canUseAskCatbird: Bool
    let togglePinDetailPane: @MainActor () -> Void
    let canTogglePinDetailPane: Bool
    let isDetailPanePinned: Bool
    let canPinDetailPane: Bool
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
      #if DEBUG
        if MacOSShellQAActivation.isEnabled {
          return true
        }
      #endif
      return appStateManager.lifecycle.isAuthenticated
        && !appStateManager.appLock.shouldWithholdContent(for: appStateManager.lifecycle)
    }

    static func canLockNow(
      isAuthenticated: Bool,
      appLockEnabled: Bool,
      isLocked: Bool
    ) -> Bool {
      isAuthenticated && appLockEnabled && !isLocked
    }

    private var canLockNow: Bool {
      Self.canLockNow(
        isAuthenticated: isAuthenticated,
        appLockEnabled: appStateManager.appLock.isEnabled,
        isLocked: appStateManager.appLock.isLocked
      )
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

        if appStateManager.appLock.allowsShorterRelock {
          Divider()

          Button {
            appStateManager.appLock.lockNow()
          } label: {
            Text("Lock Catbird", comment: "macOS app menu item to immediately lock Catbird.")
          }
          .keyboardShortcut("l", modifiers: [.command, .shift])
          .disabled(!canLockNow)
        }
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

        Button {
          windowActions?.openDrafts()
        } label: {
          Text("Drafts and Outbox…", comment: "macOS File menu item to open saved drafts and queued outbox posts.")
        }
        .keyboardShortcut("d", modifiers: [.command, .shift])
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
        ForEach(MacOSNavigationShortcut.allCases) { shortcut in
          Button {
            windowActions?.selectItem(shortcut.item)
          } label: {
            Text(shortcut.item.localizedLabel)
          }
          .keyboardShortcut(KeyEquivalent(shortcut.rawValue), modifiers: .command)
          .disabled(!isAuthenticated || windowActions == nil)
        }

        Divider()

        Button {
          windowActions?.findInSearch()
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
          windowActions?.togglePinDetailPane()
        } label: {
          if windowActions?.isDetailPanePinned == true {
            Text("Unpin Detail Pane", comment: "macOS Navigate menu item to unpin the side-by-side detail pane.")
          } else {
            Text("Pin Detail Pane", comment: "macOS Navigate menu item to pin the current detail pane side-by-side.")
          }
        }
        .keyboardShortcut("p", modifiers: [.command, .shift])
        .disabled(!isAuthenticated || windowActions?.canTogglePinDetailPane != true)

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
