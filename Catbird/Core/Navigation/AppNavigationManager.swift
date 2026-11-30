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
    var path = NavigationPath()
}

@Observable class AppNavigationManager {
    /// Canonical tab index for the Chat / Messages tab
    static let chatTabIndex: Int = 4

    @ObservationIgnored private let primarySlots: [TabPathSlot] = (0..<5).map { _ in TabPathSlot() }
    @ObservationIgnored private var extraSlots: [Int: TabPathSlot] = [:]

    private func slot(for tabIndex: Int) -> TabPathSlot {
        if tabIndex >= 0 && tabIndex < primarySlots.count {
            return primarySlots[tabIndex]
        }
        if let existing = extraSlots[tabIndex] {
            return existing
        }
        let created = TabPathSlot()
        extraSlots[tabIndex] = created
        return created
    }

    // One path per tab (computed facade backed by per-tab @Observable slots so pushing/popping
    // on one tab never invalidates NavigationStacks in inactive tabs).
    var tabPaths: [Int: NavigationPath] {
        get {
            var dict: [Int: NavigationPath] = Dictionary(minimumCapacity: primarySlots.count + extraSlots.count)
            for idx in 0..<primarySlots.count {
                dict[idx] = primarySlots[idx].path
            }
            for (idx, extra) in extraSlots {
                dict[idx] = extra.path
            }
            return dict
        }
        set {
            for idx in 0..<primarySlots.count {
                let updated = newValue[idx] ?? NavigationPath()
                if primarySlots[idx].path != updated {
                    primarySlots[idx].path = updated
                }
            }
            for (idx, updated) in newValue where idx < 0 || idx >= primarySlots.count {
                let target = slot(for: idx)
                if target.path != updated {
                    target.path = updated
                }
            }
        }
    }
    
    // Track the current tab index
    private(set) var currentTabIndex: Int = 0
    var tabSelection: ((Int) -> Void)?
    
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
    var targetMLSConversationId: String?

    // A person to start a new conversation with; the root view presents the new
    // conversation screen with them picked and clears this.
    var pendingNewConversationRecipient: NewConversationRecipient?

    // Post staged for share-to-chat; consumed once by ConversationView
    // when the matching conversation opens.
    var pendingChatShare: PendingChatShare?

    // Presents Settings as a sheet for `.settings` destinations. Pushing Settings into a tab's
    // stack would nest its own navigation stack, search field and Close button.
    var settingsPresenter: ((SettingsRoute) -> Void)?

    // Set the current tab index - called when the user switches tabs
    func updateCurrentTab(_ index: Int) {
        guard currentTabIndex != index else { return }
        currentTabIndex = index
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
        if case .settings(let route) = destination, let settingsPresenter {
            settingsPresenter(route)
            return
        }

        // Always use the current tab unless explicitly specified
        let targetTab = tabIndex ?? currentTabIndex
        
        #if os(iOS)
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
        #endif
        
        slot(for: targetTab).path.append(destination)
    }
    
    // Clear the navigation path for a tab
    func clearPath(for tabIndex: Int) {
        let targetSlot = slot(for: tabIndex)
        guard !targetSlot.path.isEmpty else { return }
        targetSlot.path = NavigationPath()
    }
    
    // Check if a tab has any navigation path items
    func hasItems(in tabIndex: Int) -> Bool {
        !slot(for: tabIndex).path.isEmpty
    }
    
    // Get a binding to the navigation path for a tab
    func pathBinding(for tabIndex: Int) -> Binding<NavigationPath> {
        let targetSlot = slot(for: tabIndex)
        return Binding(
            get: { targetSlot.path },
            set: { newPath in
                if targetSlot.path != newPath {
                    targetSlot.path = newPath
                }
            }
        )
    }
    
}
