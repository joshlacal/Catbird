//
//  AppNavigationManager.swift
//  Catbird
//
//  Created by Josh LaCalamito on 3/18/25.
//

import Observation
import SwiftUI

@Observable
private final class TabPathSlot {
  var path: CatbirdNavigationPath

  init(_ path: CatbirdNavigationPath = CatbirdNavigationPath()) {
    self.path = path
  }
}

@Observable
private final class TabReselectionSlot {
  var count: Int = 0
}

@Observable class AppNavigationManager {
  /// Canonical tab index for the Chat / Messages tab
  static let chatTabIndex: Int = 4

  // Each stack observes its slot. A push on another tab leaves that slot untouched.
  private var slots = Dictionary(uniqueKeysWithValues: (0..<5).map { ($0, TabPathSlot()) })

  // Per-tab reselection counters. Each tab observes only its own slot so re-tapping
  // one tab never invalidates the other tabs.
  @ObservationIgnored
  private let reselectionSlots: [Int: TabReselectionSlot] = Dictionary(
    uniqueKeysWithValues: (0..<5).map { ($0, TabReselectionSlot()) }
  )

  var tabPaths: [Int: CatbirdNavigationPath] {
    get { slots.mapValues(\.path) }
    set {
      for index in slots.keys where newValue[index] == nil {
        slots.removeValue(forKey: index)
      }
      for (index, path) in newValue {
        setPath(path, for: index)
      }
    }
  }

  private func setPath(_ path: CatbirdNavigationPath, for index: Int) {
    if let existing = slots[index] {
      if existing.path != path { existing.path = path }
    } else {
      slots[index] = TabPathSlot(path)
    }
  }

  // Track the current tab index and any active non-tab surface (such as a custom macOS feed or Bookmarks).
  private(set) var currentTabIndex: Int = 0
  private(set) var activeCustomSurfaceID: AnyHashable?
  var tabSelection: ((Int) -> Void)?
  var customSurfaceNavigate: ((AnyHashable, NavigationDestination) -> Bool)?

  // Target conversation for deep-link navigation (Chat tab specific)
  var targetConversationId: String? {
    didSet {
      if targetConversationId != nil { chatRootRequestID = nil }
    }
  }
  private(set) var chatRootRequestID: UUID?

  /// A Messages root request must reset the split view's selection as well as its detail path.
  func requestChatRoot() {
    targetConversationId = nil
    targetMLSConversationId = nil
    clearPath(for: Self.chatTabIndex)
    chatRootRequestID = UUID()
  }

  func consumeChatRootRequest() -> Bool {
    guard chatRootRequestID != nil else { return false }
    chatRootRequestID = nil
    return true
  }

  func consumeTargetConversation() -> String? {
    let target = targetConversationId
    targetConversationId = nil
    return target
  }

  // Target MLS conversation for deep-link navigation (Chat tab specific)
  var targetMLSConversationId: String? {
    didSet {
      if targetMLSConversationId != nil { chatRootRequestID = nil }
    }
  }

  func consumeTargetMLSConversation() -> String? {
    let target = targetMLSConversationId
    targetMLSConversationId = nil
    return target
  }

  // A person to start a new conversation with; the root view presents the new
  // conversation screen with them picked and clears this.
  var pendingNewConversationRecipient: NewConversationRecipient?

  // A handle or DID from a workspace invite link; `WorkspaceInvitePresentation` shows the
  // join screen with it filled in and clears this.
  var pendingWorkspaceInvite: String?

  // Post staged for share-to-chat; consumed once by ConversationView
  // when the matching conversation opens.
  var pendingChatShare: PendingChatShare?

  // Presents Settings as a sheet for `.settings` destinations. Pushing Settings into a tab's
  // stack would nest its own navigation stack, search field and Close button.
  var settingsPresenter: ((SettingsRoute) -> Void)?

  // Set the current tab index - called when the user switches tabs
  func updateCurrentTab(_ index: Int) {
    activeCustomSurfaceID = nil
    guard currentTabIndex != index else { return }
    currentTabIndex = index
  }

  // periphery:ignore - called from the Mac sidebar; the scan builds for iOS.
  /// Marks a non-tab surface (such as a custom feed or Bookmarks in the macOS sidebar) as active
  /// so untargeted pushes land on that surface's stack instead of Timeline's tab path.
  func setActiveCustomSurface(_ surfaceID: AnyHashable?) {
    activeCustomSurfaceID = surfaceID
  }

  // Add a method to register the tab selection callback
  func registerTabSelectionCallback(_ callback: @escaping (Int) -> Void) {
    self.tabSelection = { [weak self] index in
      self?.updateCurrentTab(index)
      callback(index)
    }
  }

  // Navigate to a destination in the current tab or a specified tab
  func navigate(to destination: NavigationDestination, in tabIndex: Int? = nil) {
    if tabIndex == nil, let surfaceID = activeCustomSurfaceID {
      navigate(to: destination, inCustomSurface: surfaceID)
      return
    }

    if case .settings(let route) = destination, let settingsPresenter {
      settingsPresenter(route)
      return
    }

    // Always use the current tab unless explicitly specified
    let targetTab = tabIndex ?? currentTabIndex

    // Special handling for conversation navigation in chat tab
    if case .conversation(let convoId) = destination, targetTab == 4 {
      // For chat tab, set the target conversation ID instead of using navigation path
      // This properly handles the NavigationSplitView architecture
      targetConversationId = convoId
      // Clear the navigation path to ensure clean navigation state
      clearPath(for: targetTab)
      return
    }

    // Special handling for MLS conversation navigation in chat tab
    if case .mlsConversation(let convoId) = destination, targetTab == 4 {
      // For chat tab, set the target MLS conversation ID instead of using navigation path
      // This properly handles the NavigationSplitView architecture
      targetMLSConversationId = convoId
      // Clear the navigation path to ensure clean navigation state
      clearPath(for: targetTab)
      return
    }

    slots[targetTab]?.path.append(destination)
  }

  /// Routes `destination` into a specific non-tab surface captured when the action began.
  func navigate(to destination: NavigationDestination, inCustomSurface surfaceID: AnyHashable) {
    if case .settings(let route) = destination, let settingsPresenter {
      settingsPresenter(route)
      return
    }
    if case .conversation(let convoId) = destination {
      targetConversationId = convoId
      clearPath(for: Self.chatTabIndex)
      return
    }
    if case .mlsConversation(let convoId) = destination {
      targetMLSConversationId = convoId
      clearPath(for: Self.chatTabIndex)
      return
    }
    if customSurfaceNavigate?(surfaceID, destination) == true {
      return
    }
    slots[currentTabIndex]?.path.append(destination)
  }

  /// Monotonically increasing reselection count for a single tab.
  func reselectionCount(for tabIndex: Int) -> Int {
    reselectionSlots[tabIndex]?.count ?? 0
  }

  /// Handles a same-tab re-tap: pops stack tabs to root first, otherwise increments
  /// only that tab's reselection slot so inactive tabs do not re-evaluate.
  func triggerTabReselection(for tabIndex: Int) {
    if popToRootForTabReselection(tabIndex) {
      return
    }
    reselectionSlots[tabIndex]?.count &+= 1
  }

  /// A pushed Home, Notifications or Profile screen consumes a tab re-tap by returning to root.
  /// Search and Messages own their re-tap handling because they also manage focus and split-view selection.
  func popToRootForTabReselection(_ tabIndex: Int) -> Bool {
    switch tabIndex {
    case 0, 2, 3:
      guard hasItems(in: tabIndex) else { return false }
      clearPath(for: tabIndex)
      return true
    default:
      return false
    }
  }

  // Clear the navigation path for a tab
  func clearPath(for tabIndex: Int) {
    setPath(CatbirdNavigationPath(), for: tabIndex)
  }

  // Check if a tab has any navigation path items
  func hasItems(in tabIndex: Int) -> Bool {
    slots[tabIndex]?.path.isEmpty == false
  }

  /// Typed routes currently on `tabIndex`'s navigation stack.
  func routes(in tabIndex: Int) -> [CatbirdRoute] {
    slots[tabIndex]?.path.routes ?? []
  }

  /// Replaces `tabIndex`'s navigation stack with `routes`.
  func setRoutes(_ routes: [CatbirdRoute], for tabIndex: Int) {
    setPath(CatbirdNavigationPath(routes), for: tabIndex)
  }

  // Get a binding to the navigation path for a tab
  func pathBinding(for tabIndex: Int) -> Binding<CatbirdNavigationPath> {
    Binding(
      get: { self.slots[tabIndex]?.path ?? CatbirdNavigationPath() },
      set: { self.setPath($0, for: tabIndex) }
    )
  }

}
