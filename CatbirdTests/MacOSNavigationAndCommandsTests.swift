//
//  MacOSNavigationAndCommandsTests.swift
//  CatbirdTests
//
//  Verifies macOS sidebar mapping, feed title resolution, macOS Settings routing/filtering,
//  and AppNavigationManager conversation deep-link routing.
//

import Foundation
import Petrel
import Testing
@testable import Catbird

@MainActor
@Suite("macOS Navigation & Settings Polish")
struct MacOSNavigationAndCommandsTests {

  @Test("AppNavigationManager dispatches registered tab selection and settings presenter callbacks")
  func navigationManagerDispatchesTabAndSettingsCallbacks() {
    let manager = AppNavigationManager()
    var selectedTabs: [Int] = []
    manager.registerTabSelectionCallback { index in
      selectedTabs.append(index)
    }

    manager.tabSelection?(2)
    #expect(selectedTabs == [2])
    #expect(manager.currentTabIndex == 2)

    var presentedRoutes: [SettingsRoute] = []
    manager.settingsPresenter = { route in
      presentedRoutes.append(route)
    }
    manager.navigate(to: .settings(SettingsRoute(target: SettingsTarget(screen: .appearance))))
    #expect(presentedRoutes.count == 1)
    #expect(presentedRoutes.first?.target.screen == .appearance)
  }

  @Test("SettingsSearchSummaryFormatter formats breadcrumb, scope, and optional live value consistently")
  func settingsSearchSummaryFormatting() {
    let entry = SettingsSearchEntry(
      title: "Autoplay Videos",
      breadcrumb: "Media & Links",
      scope: "Current account",
      aliases: [],
      target: SettingsTarget(screen: .mediaLinks, control: .init(rawValue: "media.autoplayVideos"))
    )

    #expect(
      SettingsSearchSummaryFormatter.summary(for: entry, confirmedValue: nil)
        == "Media & Links · Current account"
    )
    #expect(
      SettingsSearchSummaryFormatter.summary(for: entry, confirmedValue: "")
        == "Media & Links · Current account"
    )
    #expect(
      SettingsSearchSummaryFormatter.summary(for: entry, confirmedValue: "On")
        == "Media & Links · Current account · On"
    )

    #expect(SettingsSearchSummaryFormatter.booleanLabel(true) == "On")
    #expect(SettingsSearchSummaryFormatter.booleanLabel(false) == "Off")
    #expect(SettingsSearchSummaryFormatter.themeLabel(for: "system") == "Follow System")
    #expect(SettingsSearchSummaryFormatter.themeLabel(for: "light") == "Light")
    #expect(SettingsSearchSummaryFormatter.themeLabel(for: "dark") == "Dark")
    #expect(SettingsSearchSummaryFormatter.fontSizeLabel(for: "small") == "Small")
    #expect(SettingsSearchSummaryFormatter.fontSizeLabel(for: "default") == "Default")
    #expect(SettingsSearchSummaryFormatter.fontSizeLabel(for: "large") == "Large")
    #expect(SettingsSearchSummaryFormatter.fontSizeLabel(for: "extraLarge") == "Extra Large")
    #expect(SettingsSearchSummaryFormatter.appLockLabel(isEnabled: false, timeout: .fiveMinutes) == "Off")
    #expect(
      SettingsSearchSummaryFormatter.appLockLabel(isEnabled: true, timeout: .immediately)
        == "On · Immediately"
    )
    #expect(
      SettingsSearchSummaryFormatter.appLockLabel(isEnabled: true, timeout: .fiveMinutes)
        == "On · After 5 minutes"
    )
  }

  @Test("SettingsCatalog preserves canonical hub owners and legacy search aliases")
  func settingsCatalogCanonicalOwnersAndAliases() {
    let backupResults = SettingsCatalog.search("Encrypted Chat Backups")
    #expect(
      backupResults.contains {
        $0.title == "Chat Backup & Recovery"
          && $0.target.screen == .accountSecurity
          && $0.target.control?.rawValue == "account.labyrinthBackup"
      }
    )

    let deviceResults = SettingsCatalog.search("Authorized Devices")
    #expect(
      deviceResults.contains {
        $0.title == "Devices"
          && $0.target.screen == .accountSecurity
          && $0.target.control?.rawValue == "account.mlsDevices"
      }
    )

    let diagnosticsResults = SettingsCatalog.search("Diagnostics")
    #expect(diagnosticsResults.contains { $0.target.screen == .troubleshooting })

    let checkupResults = SettingsCatalog.search("Chat Checkup")
    #expect(
      checkupResults.contains {
        $0.target.screen == .messages && $0.target.control?.rawValue == "messages.chatCheckup"
      }
    )

    let logsResults = SettingsCatalog.search("System Logs")
    #expect(logsResults.contains { $0.target.screen == .systemLogs })

    let reportResults = SettingsCatalog.search("Report a Problem")
    #expect(
      reportResults.contains {
        $0.target.screen == .helpAbout && $0.target.control?.rawValue == "support.reportProblem"
      }
    )

    for query in ["passcode", "timeout", "auto-lock"] {
      let appLockResults = SettingsCatalog.search(query)
      #expect(
        appLockResults.contains {
          $0.target.screen == .accountSecurity && $0.target.control?.rawValue == "account.appLock"
        }
      )
    }
  }

  @Test("SettingsCatalog labels Ask Catbird Quiet Assists as This device and Model/History as account-scoped")
  func settingsCatalogAskCatbirdScopes() {
    let quietAssistControlIDs: Set<String> = [
      "askCatbird.threadSummarizePill",
      "askCatbird.composerWritingTools",
      "askCatbird.catchUpPrompt"
    ]
    for controlID in quietAssistControlIDs {
      let match = SettingsCatalog.entries.first { $0.target.control?.rawValue == controlID }
      #expect(match?.scope == "This device")
    }

    let accountScopedAskCatbirdIDs: Set<String> = [
      "askCatbird.modelRoute",
      "askCatbird.history",
      "askCatbird.clearHistory"
    ]
    for controlID in accountScopedAskCatbirdIDs {
      let match = SettingsCatalog.entries.first { $0.target.control?.rawValue == controlID }
      #expect(match?.scope == "Current account on this device")
    }
  }

  #if os(macOS)
  @Test("SidebarItem maps canonical tab indices bidirectionally")
  func sidebarItemTabIndexMapping() {
    #expect(SidebarItem(tabIndex: 0) == .feed(.timeline))
    #expect(SidebarItem(tabIndex: 1) == .search)
    #expect(SidebarItem(tabIndex: 2) == .notifications)
    #expect(SidebarItem(tabIndex: 3) == .profile)
    #expect(SidebarItem(tabIndex: 4) == .chat)
    #expect(SidebarItem(tabIndex: 99) == nil)

    #expect(SidebarItem.feed(.timeline).tabIndex == 0)
    #expect(SidebarItem.search.tabIndex == 1)
    #expect(SidebarItem.notifications.tabIndex == 2)
    #expect(SidebarItem.profile.tabIndex == 3)
    #expect(SidebarItem.chat.tabIndex == 4)
    #expect(SidebarItem.bookmarks.tabIndex == nil)
  }

  @Test("SidebarItem.resolvedFeedTitle prefers cached name and never leaks raw AT URIs")
  func sidebarItemFeedTitleResolution() throws {
    let feedURI = try ATProtocolURI(uriString: "at://did:plc:example123/app.bsky.feed.generator/whats-hot")
    let listURI = try ATProtocolURI(uriString: "at://did:plc:example123/app.bsky.graph.list/design-team")

    #expect(SidebarItem.resolvedFeedTitle(for: .feed(feedURI), cachedTitle: "Discover") == "Discover")
    #expect(SidebarItem.resolvedFeedTitle(for: .feed(feedURI), cachedTitle: nil) == "whats-hot")
    #expect(!SidebarItem.resolvedFeedTitle(for: .feed(feedURI), cachedTitle: nil).contains("at://"))
    #expect(SidebarItem.resolvedFeedTitle(for: .list(listURI), cachedTitle: nil) == "design-team")
    #expect(!SidebarItem.resolvedFeedTitle(for: .list(listURI), cachedTitle: nil).contains("at://"))
  }

  @Test("MacOSSettingsPane maps deep-linked subscreens to their root sidebar category")
  func macOSSettingsRootPaneMapping() {
    #expect(MacOSSettingsPane.rootPane(for: .accountDetails) == .screen(.accountSecurity))
    #expect(MacOSSettingsPane.rootPane(for: .feedFiltering) == .screen(.feedsDiscovery))
    #expect(MacOSSettingsPane.rootPane(for: .mutedAccounts) == .screen(.moderation))
    #expect(MacOSSettingsPane.rootPane(for: .textReadability) == .screen(.accessibility))
    #expect(MacOSSettingsPane.rootPane(for: .appIcon) == .screen(.appearance))
    #expect(MacOSSettingsPane.rootPane(for: .providers) == .screen(.advanced))
    #expect(MacOSSettingsPane.rootPane(for: .troubleshooting) == .screen(.advanced))
    #expect(MacOSSettingsPane.rootPane(for: .systemLogs) == .screen(.advanced))
    #expect(MacOSSettingsPane.rootPane(for: .messages) == .screen(.messages))
    #expect(MacOSSettingsPane.rootPane(for: .intelligenceOnboarding) == .screen(.feedsDiscovery))
    #expect(MacOSSettingsPane.rootPane(for: .askCatbird) == .screen(.askCatbird))

    let sidebarPanes = Set(SettingsCatalog.homeGroups.flatMap(\.1).map(MacOSSettingsPane.screen))
    for screen in SettingsScreenID.allCases {
      #expect(sidebarPanes.contains(MacOSSettingsPane.rootPane(for: screen)))
    }
  }

  @Test("MacOSSettingsPane search omits iOS-only App Icon and keeps App Lock without biometrics")
  func macOSSettingsSearchFiltering() {
    let iconResults = MacOSSettingsPane.filteredSearchResults(for: "App Icon", supportsBiometrics: true)
    #expect(iconResults.allSatisfy { $0.target.screen != .appIcon })

    let lockWithoutBiometrics = MacOSSettingsPane.filteredSearchResults(
      for: "Require App Unlock",
      supportsBiometrics: false
    )
    #expect(lockWithoutBiometrics.contains { $0.target.control?.rawValue == "account.appLock" })

    let lockWithBiometrics = MacOSSettingsPane.filteredSearchResults(
      for: "Require App Unlock",
      supportsBiometrics: true
    )
    #expect(lockWithBiometrics.contains { $0.target.control?.rawValue == "account.appLock" })
  }

  @Test("MacOSAppCommands.canLockNow requires authenticated, unlocked session with App Lock on")
  func macOSLockCommandAvailability() {
    #expect(MacOSAppCommands.canLockNow(isAuthenticated: true, appLockEnabled: true, isLocked: false))
    #expect(!MacOSAppCommands.canLockNow(isAuthenticated: false, appLockEnabled: true, isLocked: false))
    #expect(!MacOSAppCommands.canLockNow(isAuthenticated: true, appLockEnabled: false, isLocked: false))
    #expect(!MacOSAppCommands.canLockNow(isAuthenticated: true, appLockEnabled: true, isLocked: true))
  }

  @Test("MacOSSettingsRouteCoordinator consumes pending target once")
  func macOSSettingsRouteCoordinatorConsumesOnce() {
    let coordinator = MacOSSettingsRouteCoordinator.shared
    coordinator.request(SettingsRoute(target: SettingsTarget(screen: .appearance)))
    let first = coordinator.consumeTarget()
    let second = coordinator.consumeTarget()
    #expect(first?.screen == .appearance)
    #expect(second == nil)
  }

  @Test("macOSNonEmpty treats nil, empty, and whitespace-only display names as nil")
  func macOSNonEmptyStringFallback() {
    let nilName: String? = nil
    let emptyName: String? = ""
    let whitespaceName: String? = "   \n\t "
    let realName: String? = "  Catbird Bot  "

    #expect(nilName.macOSNonEmpty == nil)
    #expect(emptyName.macOSNonEmpty == nil)
    #expect(whitespaceName.macOSNonEmpty == nil)
    #expect(realName.macOSNonEmpty == "Catbird Bot")
  }

  @Test("MacOSUnifiedSidebar preserves Timeline index when merging reordered pinned feeds")
  func sidebarFeedReorderPreservesHiddenSlotPositions() {
    // Custom feed pinned BEFORE Timeline (making customA the account's default feed).
    let originalPinned = [
      "at://did:plc:one/app.bsky.feed.generator/customA",
      "following",
      "at://did:plc:one/app.bsky.feed.generator/customB",
      "at://did:plc:one/app.bsky.feed.generator/customC"
    ]
    let reorderedVisible = [
      "at://did:plc:one/app.bsky.feed.generator/customA",
      "at://did:plc:one/app.bsky.feed.generator/customC",
      "at://did:plc:one/app.bsky.feed.generator/customB"
    ]

    let merged = MacOSUnifiedSidebar.mergingReorderedVisibleFeeds(
      reorderedVisible,
      into: originalPinned,
      isHidden: { SystemFeedTypes.isTimelineFeed($0) }
    )

    // Timeline remains at index 1 and customA remains the default first feed.
    #expect(merged == [
      "at://did:plc:one/app.bsky.feed.generator/customA",
      "following",
      "at://did:plc:one/app.bsky.feed.generator/customC",
      "at://did:plc:one/app.bsky.feed.generator/customB"
    ])

    // Timeline at index 0 also stays at index 0.
    let timelineFirst = ["following", "feed1", "feed2"]
    let mergedFirst = MacOSUnifiedSidebar.mergingReorderedVisibleFeeds(
      ["feed2", "feed1"],
      into: timelineFirst,
      isHidden: { SystemFeedTypes.isTimelineFeed($0) }
    )
    #expect(mergedFirst == ["following", "feed2", "feed1"])
  }

  @Test("MacOSRefreshScope matches only notifications targeting the same sceneID")
  func refreshScopeFiltersBySceneID() {
    let windowA = UUID()
    let windowB = UUID()

    let matching = Notification(
      name: .macOSRefreshActiveContent,
      object: nil,
      userInfo: [MacOSRefreshScope.sceneIDUserInfoKey: windowA]
    )
    let unscoped = Notification(name: .macOSRefreshActiveContent, object: nil, userInfo: nil)

    #expect(MacOSRefreshScope.matches(matching, sceneID: windowA))
    #expect(!MacOSRefreshScope.matches(matching, sceneID: windowB))
    #expect(!MacOSRefreshScope.matches(matching, sceneID: nil))
    #expect(!MacOSRefreshScope.matches(unscoped, sceneID: windowA))
  }
  #endif
}

#if os(macOS)
  extension MacOSNavigationAndCommandsTests {
    @Test("Sidebar hints and the Navigate menu share one shortcut map, with Profile in the header")
    func navigationShortcuts() {
      let destinations: [SidebarItem] = [.feed(.timeline), .search, .notifications, .chat, .profile, .bookmarks]
      #expect(MacOSNavigationShortcut.allCases.map(\.item) == destinations)
      #expect(MacOSNavigationShortcut.allCases.map(\.rawValue) == Array("123456"))
      #expect(MacOSNavigationShortcut.sidebarRows.map(\.item) == destinations.filter { $0 != .profile })
    }

    @Test("Custom feed and list links keep their destinations, even with timeline-like names")
    func sidebarDestinations() throws {
      let generator = try ATProtocolURI(uriString: "at://did:plc:one/app.bsky.feed.generator/following-plus")
      let list = try ATProtocolURI(uriString: "at://did:plc:one/app.bsky.graph.list/timeline")
      #expect(MacOSUnifiedSidebar.feedType(for: generator) == .feed(generator))
      #expect(MacOSUnifiedSidebar.feedType(for: list) == .list(list))
    }

    @Test("Refresh reaches one visible destination, including a thread opened from a root tab")
    func refreshRouting() {
      #expect(MacOSRefreshScope.route(for: .search, hasDetail: false) == .search)
      #expect(MacOSRefreshScope.route(for: .notifications, hasDetail: false) == .notifications)
      for item in MacOSNavigationShortcut.allCases.map(\.item) {
        #expect(MacOSRefreshScope.route(for: item, hasDetail: true) == .activeContent)
        if item != .search && item != .notifications {
          #expect(MacOSRefreshScope.route(for: item, hasDetail: false) == .activeContent)
        }
      }
    }

    @Test("Sidebar shortcut hints isolate LTR order so RTL windows never reverse ⌘ and digits")
    func shortcutHintLTRIsolation() {
      for shortcut in MacOSNavigationShortcut.allCases {
        #expect(shortcut.hintText == "\u{2066}⌘\(shortcut.rawValue)\u{2069}")
      }
    }

    @Test("MacOSRefreshGate ignores obscured views and coalesces concurrent refreshes per window")
    func refreshGateVisibilityAndCoalescing() {
      let windowA = UUID()
      let windowB = UUID()
      let noteA = Notification(
        name: .macOSRefreshActiveContent,
        object: nil,
        userInfo: [MacOSRefreshScope.sceneIDUserInfoKey: windowA]
      )
      let noteB = Notification(
        name: .macOSRefreshActiveContent,
        object: nil,
        userInfo: [MacOSRefreshScope.sceneIDUserInfoKey: windowB]
      )

      var gate = MacOSRefreshGate()
      // Obscured / off-screen view must ignore refresh broadcasts.
      let hiddenAttempt = gate.beginNotificationRefresh(noteA, sceneID: windowA)
      #expect(!hiddenAttempt)

      gate.setVisible(true)
      // Other windows are ignored.
      let wrongWindowAttempt = gate.beginNotificationRefresh(noteB, sceneID: windowA)
      let missingSceneAttempt = gate.beginNotificationRefresh(noteA, sceneID: nil)
      #expect(!wrongWindowAttempt)
      #expect(!missingSceneAttempt)

      // Visible matching window starts refresh and coalesces concurrent triggers.
      let visibleAttempt = gate.beginNotificationRefresh(noteA, sceneID: windowA)
      let duplicateBroadcastAttempt = gate.beginNotificationRefresh(noteA, sceneID: windowA)
      let concurrentManualAttempt = gate.beginManualRefresh()
      #expect(visibleAttempt)
      #expect(!duplicateBroadcastAttempt)
      #expect(!concurrentManualAttempt)

      gate.endRefresh()
      // After completion, hiding the view blocks subsequent broadcasts again.
      gate.setVisible(false)
      let rehiddenAttempt = gate.beginNotificationRefresh(noteA, sceneID: windowA)
      let manualAfterEndAttempt = gate.beginManualRefresh()
      #expect(!rehiddenAttempt)
      #expect(manualAfterEndAttempt)
      gate.endRefresh()
    }
  }
#endif
