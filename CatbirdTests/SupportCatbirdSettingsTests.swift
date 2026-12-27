import Foundation
import Testing
@testable import Catbird

@Suite("Support Catbird Settings Entry Points & Routing")
struct SupportCatbirdSettingsTests {
  // MARK: - SettingsCatalog Search & Home Groups

  @Test("SettingsCatalog includes Support Catbird as a top-level home group entry")
  func homeGroupsIncludeSupportCatbird() {
    let allHomeScreens = SettingsCatalog.homeGroups.flatMap(\.1)
    #expect(allHomeScreens.contains(.supportCatbird))
  }

  @Test(
    "SettingsCatalog.search returns Support Catbird for tipping and support queries",
    arguments: ["tip", "tip jar", "donate", "sponsor", "support catbird", "support"]
  )
  func settingsCatalogSearchReturnsSupportCatbird(query: String) {
    let results = SettingsCatalog.search(query)
    #expect(results.contains { $0.target.screen == .supportCatbird })
    #expect(results.first?.target.screen == .supportCatbird)
  }

  @Test("SettingsCatalog indexes the support.tipJar focus anchor on Support Catbird")
  func settingsCatalogIndexesTipJarControl() {
    let tipJarResults = SettingsCatalog.search("tip jar")
    #expect(tipJarResults.contains {
      $0.target == SettingsTarget(
        screen: .supportCatbird,
        control: SettingsControlID(rawValue: "support.tipJar")
      )
    })
  }

  @Test("SettingsCatalog replaces Replay Tips alias with Replay Welcome on support.replayTips")
  func replayWelcomeReplacesReplayTipsAlias() {
    let replayEntry = SettingsCatalog.entries.first {
      $0.target.control?.rawValue == "support.replayTips"
    }
    #expect(replayEntry != nil)
    #expect(replayEntry?.aliases.contains("Replay Welcome") == true)
    #expect(replayEntry?.aliases.contains("Replay Tips") == false)
  }

  // MARK: - SettingsRoute Deep Links

  @Test(
    "SettingsRoute(routePath:) resolves support, tip-jar, and tips to Support Catbird",
    arguments: ["support", "/support", "tip-jar", "tips", "supportCatbird"]
  )
  func settingsRouteResolvesSupportPaths(path: String) {
    let route = SettingsRoute(routePath: path)
    #expect(route == .support)
    #expect(route?.target.screen == .supportCatbird)
  }

  @Test("SettingsRoute(rawValue:) resolves supportCatbird/support.tipJar control focus")
  func settingsRouteResolvesTipJarControlAnchor() {
    let route = SettingsRoute(rawValue: "supportCatbird/support.tipJar")
    #expect(route?.target == SettingsTarget(
      screen: .supportCatbird,
      control: SettingsControlID(rawValue: "support.tipJar")
    ))
  }

  // MARK: - macOS Settings Pane & Coordinator

  #if os(macOS)
  @Test("MacOSSettingsPane routes Support Catbird to its dedicated sidebar pane")
  @MainActor
  func macOSSettingsPaneRoutesSupportCatbird() {
    #expect(MacOSSettingsPane.rootPane(for: .supportCatbird) == .screen(.supportCatbird))
      #expect(MacOSSettingsPane.screen(.supportCatbird).systemImage == "heart.fill")
      #expect(MacOSSettingsPane.screen(.supportCatbird).iconFamily == .support)
  }

  @Test("MacOSSettingsRouteCoordinator routes SettingsRoute.support to Support Catbird")
  @MainActor
  func macOSSettingsCoordinatorRoutesSupport() {
    let coordinator = MacOSSettingsRouteCoordinator.shared
    coordinator.request(.support)
    let consumed = coordinator.consumeTarget()
    #expect(consumed == SettingsTarget(screen: .supportCatbird))
    #expect(coordinator.consumeTarget() == nil)
  }
  #endif
}
