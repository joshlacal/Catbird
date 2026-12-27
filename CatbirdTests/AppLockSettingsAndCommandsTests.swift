//
//  AppLockSettingsAndCommandsTests.swift
//  CatbirdTests
//
//  Verifies App Lock Settings search aliases, active timeout summary formatting,
//  and macOS Lock Catbird command availability.
//

import Testing

@testable import Catbird

@MainActor
@Suite("App Lock Settings & Commands")
struct AppLockSettingsAndCommandsTests {

  @Test("SettingsSearchSummaryFormatter formats App Lock state with active timeout")
  func appLockSearchSummaryFormatting() {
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

  @Test("SettingsCatalog maps passcode and timeout search queries to App Lock")
  func settingsCatalogAppLockAliases() {
    for query in ["passcode", "timeout", "auto-lock"] {
      let appLockResults = SettingsCatalog.search(query)
      #expect(
        appLockResults.contains {
          $0.target.screen == .accountSecurity && $0.target.control?.rawValue == "account.appLock"
        }
      )
    }
  }

  #if os(macOS)
    @Test("MacOSAppCommands.canLockNow requires authenticated, unlocked session with App Lock on")
    func macOSLockCommandAvailability() {
      #expect(MacOSAppCommands.canLockNow(isAuthenticated: true, appLockEnabled: true, isLocked: false))
      #expect(!MacOSAppCommands.canLockNow(isAuthenticated: false, appLockEnabled: true, isLocked: false))
      #expect(!MacOSAppCommands.canLockNow(isAuthenticated: true, appLockEnabled: false, isLocked: false))
      #expect(!MacOSAppCommands.canLockNow(isAuthenticated: true, appLockEnabled: true, isLocked: true))
    }
  #endif
}
