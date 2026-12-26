import Foundation
import Petrel
import SwiftData
import Testing
@testable import Catbird

@Suite("Settings runtime propagation", .serialized)
@MainActor
struct AppStateAccentChangeTests {
  /// Settings reach the theme and fonts only through the active account's state: the
  /// `AppSettingsChanged` observer ignores any other, so an outgoing account cannot restyle the app.
  /// Each case makes its state the active one, as the app does, and restores the previous lifecycle.
  private func activate(_ state: AppState) -> () -> Void {
    let previous = AppStateManager.shared.lifecycle
    AppStateManager.shared.setLifecycleForTesting(.authenticated(state))
    return { AppStateManager.shared.setLifecycleForTesting(previous) }
  }

  @Test("Consecutive accent-only changes reach the active theme")
  func consecutiveAccentChangesApply() async throws {
    let accountDID = "did:plc:accentsettingstest"
    let container = try ModelContainer(
      for: AppSettingsModel.self, Preferences.self,
      configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
    )
    TestSettingsStores.retain(container)
    let model = AppSettingsModel(accountDID: accountDID)
    container.mainContext.insert(model)
    try container.mainContext.save()
    let client = await ATProtoClient(baseURL: URL(string: "http://127.0.0.1:1")!)
    let state = AppState(userDID: accountDID, client: client)
    let restoreLifecycle = activate(state)
    defer { restoreLifecycle() }
    defer { state.cleanup() }
    state.initializePreferencesManager(with: container.mainContext)
    let originalTheme = state.appSettings.theme
    let originalFont = state.appSettings.fontStyle

    // The first change establishes the hash; a second accent-only edit must not be dropped.
    for accent in [AccentColorOption.twilight, .lavender] {
      state.appSettings.accentColor = accent.rawValue
      for _ in 0..<150 {
        if state.themeManager.currentAccentColor == accent { break }
        try await Task.sleep(for: .milliseconds(20))
      }
      #expect(state.themeManager.currentAccentColor == accent)
      let persisted = try ModelContext(container).fetch(FetchDescriptor<AppSettingsModel>())
      #expect(persisted.first(where: { $0.id == model.id })?.accentColor == accent.rawValue)
    }
    #expect(state.appSettings.theme == originalTheme)
    #expect(state.appSettings.fontStyle == originalFont)
  }

  @Test("Retrying a failed settings load updates the active font manager")
  func retryLoadAppliesRecoveredTypography() async throws {
    let accountDID = "did:plc:settingsfontrecovery"
    let container = try ModelContainer(
      for: AppSettingsModel.self, Preferences.self,
      configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
    )
    TestSettingsStores.retain(container)
    let model = AppSettingsModel(accountDID: accountDID)
    container.mainContext.insert(model)
    try container.mainContext.save()
    let client = await ATProtoClient(baseURL: URL(string: "http://127.0.0.1:1")!)
    let state = AppState(userDID: accountDID, client: client)
    let restoreLifecycle = activate(state)
    defer { restoreLifecycle() }
    defer { state.cleanup() }
    let live = AppSettings.Persistence.live
    var failFetch = true
    state.appSettings.persistence = .init(
      fetch: { context, did in
        if failFetch {
          failFetch = false
          throw CocoaError(.persistentStoreOperation)
        }
        return try live.fetch(context, did)
      },
      save: live.save
    )
    state.initializePreferencesManager(with: container.mainContext)
    #expect(state.appSettings.persistenceState == .unavailable)
    // Choose a saved value different from the fallback that is actually active.
    let recoveredStyle = state.fontManager.fontStyle == "serif" ? "monospaced" : "serif"
    model.fontStyle = recoveredStyle
    try container.mainContext.save()

    state.appSettings.retryPersistence()
    #expect(state.appSettings.persistenceState == .ready)
    for _ in 0..<150 {
      if state.fontManager.fontStyle == recoveredStyle { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(state.fontManager.fontStyle == recoveredStyle)
  }

  /// An active account with saved settings, on a device whose own Bold Text is off.
  private func makeActiveState(
    accountDID: String, saved: (AppSettingsModel) -> Void = { _ in }
  ) async throws -> (state: AppState, finish: () -> Void) {
    let container = try ModelContainer(
      for: AppSettingsModel.self, Preferences.self,
      configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
    )
    TestSettingsStores.retain(container)
    let model = AppSettingsModel(accountDID: accountDID)
    saved(model)
    container.mainContext.insert(model)
    try container.mainContext.save()
    let client = await ATProtoClient(baseURL: URL(string: "http://127.0.0.1:1")!)
    let state = AppState(userDID: accountDID, client: client)
    state.appSettings.refreshSystemAccessibility(.init())
    let restoreLifecycle = activate(state)
    state.initializePreferencesManager(with: container.mainContext)
    return (
      state,
      {
        state.cleanup()
        restoreLifecycle()
      }
    )
  }

  private func wait(until condition: () -> Bool) async throws {
    for _ in 0..<150 where !condition() {
      try await Task.sleep(for: .milliseconds(20))
    }
  }

  @Test("Switching Bold Text on or off changes the text without touching another setting")
  func boldTextAloneApplies() async throws {
    let (state, finish) = try await makeActiveState(accountDID: "did:plc:boldtextalone")
    defer { finish() }
    #expect(!state.fontManager.effectiveBoldText)

    for isOn in [true, false] {
      let redraws = state.fontDidChange
      state.appSettings.boldText = isOn
      try await wait { state.fontManager.effectiveBoldText == isOn && state.fontDidChange > redraws }
      #expect(state.fontManager.effectiveBoldText == isOn)
      #expect(state.fontDidChange > redraws, "The feed redraws only when this counter moves")
    }
  }

  @Test("Bold Text saved for an account is on once its settings load")
  func savedBoldTextAppliesOnLoad() async throws {
    let (state, finish) = try await makeActiveState(accountDID: "did:plc:boldtextsaved") { $0.boldText = true }
    defer { finish() }
    #expect(state.appSettings.boldText)
    #expect(state.fontManager.effectiveBoldText)
  }

  @Test("Changing another text setting keeps Bold Text on")
  func otherTextSettingKeepsBoldText() async throws {
    let (state, finish) = try await makeActiveState(accountDID: "did:plc:boldtextkept") { $0.boldText = true }
    defer { finish() }
    state.fontManager.effectiveBoldText = true

    state.appSettings.fontSize = "large"
    try await wait { state.fontManager.fontSize == "large" }
    #expect(state.fontManager.fontSize == "large")
    #expect(state.fontManager.effectiveBoldText)
  }

  @Test("A saved accent change on an account that is not the active one leaves the theme alone")
  func inactiveAccountChangeLeavesTheme() async throws {
    let accountDID = "did:plc:inactiveaccentsettings"
    let container = try ModelContainer(
      for: AppSettingsModel.self, Preferences.self,
      configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
    )
    TestSettingsStores.retain(container)
    let model = AppSettingsModel(accountDID: accountDID)
    container.mainContext.insert(model)
    try container.mainContext.save()
    let client = await ATProtoClient(baseURL: URL(string: "http://127.0.0.1:1")!)
    let state = AppState(userDID: accountDID, client: client)
    defer { state.cleanup() }
    state.initializePreferencesManager(with: container.mainContext)
    let before = state.themeManager.currentAccentColor
    let accent: AccentColorOption = before == .twilight ? .lavender : .twilight

    state.appSettings.accentColor = accent.rawValue
    var saved = false
    for _ in 0..<150 where !saved {
      try await Task.sleep(for: .milliseconds(20))
      saved = try ModelContext(container).fetch(FetchDescriptor<AppSettingsModel>())
        .first(where: { $0.id == model.id })?.accentColor == accent.rawValue
    }
    #expect(saved, "The change must be saved, so only the theme hand-off is under test")
    // Longer than the settings observer's debounce.
    try await Task.sleep(for: .milliseconds(500))
    #expect(state.themeManager.currentAccentColor == before)
  }

  @Test("PreferencesManager keeps its SwiftData container alive until AppState.cleanup detaches it")
  func preferencesManagerKeepsContainerAliveUntilCleanupDetachesIt() async throws {
    let accountDID = "did:plc:prefsContainerLifetime"
    let client = await ATProtoClient(baseURL: URL(string: "http://127.0.0.1:1")!)
    let state = AppState(userDID: accountDID, client: client)
    defer { state.cleanup() }
    weak var weakContainer: ModelContainer?

    do {
      let container = try ModelContainer(
        for: AppSettingsModel.self, Preferences.self,
        configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
      )
      weakContainer = container
      container.mainContext.insert(AppSettingsModel(accountDID: accountDID))
      container.mainContext.insert(Preferences(accountDID: accountDID))
      try container.mainContext.save()
      state.initializePreferencesManager(with: container.mainContext)
    }

    // Without retaining the container alongside ModelContext, SwiftData traps on the next fetch.
    try #require(weakContainer != nil, "Bound ModelContext must keep its ModelContainer alive")
    let loaded = try await state.preferencesManager.loadPreferences()
    #expect(loaded?.accountDID == accountDID)

    state.cleanup()
    await #expect(throws: PreferencesManagerError.modelContextNotInitialized) {
      _ = try await state.preferencesManager.loadPreferences()
    }
    #expect(weakContainer == nil, "AppState.cleanup must release the retained ModelContainer")
  }
}
