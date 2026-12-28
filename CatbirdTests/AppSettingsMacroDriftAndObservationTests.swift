import Foundation
import Observation
import os
import SwiftData
import SwiftUI
import Testing
@testable import Catbird

@Suite("AppSettings macro drift fixes and per-key observation", .serialized)
@MainActor
struct AppSettingsMacroDriftAndObservationTests {

  // MARK: - Drift Bug (a): letterSpacing migration & reset

  @Test("letterSpacing migrates from account-scoped and legacy UserDefaults")
  func letterSpacingMigratesFromUserDefaults() {
    let suiteName = "blue.catbird.tests.letterSpacing.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let did = "did:plc:letter-spacing-migrate"
    defaults.set("tight", forKey: "letterSpacing")

    let legacyModel = AppSettingsModel(accountDID: did)
    legacyModel.migrateFromUserDefaults(
      accountDID: did,
      includeLegacyFallback: true,
      writeWidgetBackup: false,
      defaults: defaults
    )
    #expect(legacyModel.letterSpacing == "tight")

    defaults.set("loose", forKey: AppSettingsModel.scopedKey("letterSpacing", accountDID: did))
    let scopedModel = AppSettingsModel(accountDID: did)
    scopedModel.migrateFromUserDefaults(
      accountDID: did,
      includeLegacyFallback: false,
      writeWidgetBackup: false,
      defaults: defaults
    )
    #expect(scopedModel.letterSpacing == "loose")
  }

  @Test("letterSpacing resets to normal in both AppSettingsModel and AppSettings resetToDefaults")
  func letterSpacingResetsToDefault() throws {
    let fixture = try IsolatedSettingsFixture()
    defer { fixture.cleanUp() }

    // Direct model resetToDefaults
    let directModel = AppSettingsModel(accountDID: fixture.did)
    directModel.letterSpacing = "loose"
    directModel.resetToDefaults()
    #expect(directModel.letterSpacing == "normal")

    // Full AppSettings.resetToDefaults() + persistence + observation
    fixture.settings.letterSpacing = "loose"
    #expect(fixture.settings.persistPendingChanges())
    #expect(try fixture.storedRow()?.letterSpacing == "loose")

    let notified = OSAllocatedUnfairLock(initialState: 0)
    withObservationTracking {
      _ = fixture.settings.letterSpacing
    } onChange: {
      notified.withLock { $0 += 1 }
    }

    fixture.settings.resetToDefaults()
    #expect(fixture.settings.letterSpacing == "normal")
    #expect(notified.withLock { $0 } == 1)
    #expect(fixture.settings.persistPendingChanges())
    #expect(try fixture.storedRow()?.letterSpacing == "normal")
  }

  // MARK: - Drift Bug (b): sensitiveContentScanningEnabled migration & reset

  @Test("sensitiveContentScanningEnabled migrates from account-scoped and legacy UserDefaults")
  func sensitiveContentScanningMigratesFromUserDefaults() {
    let suiteName = "blue.catbird.tests.sensitiveScan.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let did = "did:plc:sensitive-scan-migrate"
    defaults.set(false, forKey: "sensitiveContentScanningEnabled")

    let legacyModel = AppSettingsModel(accountDID: did)
    legacyModel.migrateFromUserDefaults(
      accountDID: did,
      includeLegacyFallback: true,
      writeWidgetBackup: false,
      defaults: defaults
    )
    #expect(legacyModel.sensitiveContentScanningEnabled == false)

    defaults.set(
      false,
      forKey: AppSettingsModel.scopedKey("sensitiveContentScanningEnabled", accountDID: did)
    )
    let scopedModel = AppSettingsModel(accountDID: did)
    scopedModel.migrateFromUserDefaults(
      accountDID: did,
      includeLegacyFallback: false,
      writeWidgetBackup: false,
      defaults: defaults
    )
    #expect(scopedModel.sensitiveContentScanningEnabled == false)
  }

  @Test("sensitiveContentScanningEnabled resets to true in both model and AppSettings resetToDefaults")
  func sensitiveContentScanningResetsToDefault() throws {
    let fixture = try IsolatedSettingsFixture()
    defer { fixture.cleanUp() }

    let directModel = AppSettingsModel(accountDID: fixture.did)
    directModel.sensitiveContentScanningEnabled = false
    directModel.resetToDefaults()
    #expect(directModel.sensitiveContentScanningEnabled == true)

    fixture.settings.sensitiveContentScanningEnabled = false
    #expect(fixture.settings.persistPendingChanges())
    #expect(try fixture.storedRow()?.sensitiveContentScanningEnabled == false)

    let notified = OSAllocatedUnfairLock(initialState: 0)
    withObservationTracking {
      _ = fixture.settings.sensitiveContentScanningEnabled
    } onChange: {
      notified.withLock { $0 += 1 }
    }

    fixture.settings.resetToDefaults()
    #expect(fixture.settings.sensitiveContentScanningEnabled == true)
    #expect(notified.withLock { $0 } == 1)
    #expect(fixture.settings.persistPendingChanges())
    #expect(try fixture.storedRow()?.sensitiveContentScanningEnabled == true)
  }

  // MARK: - Drift Bug (c): prioritizeFollowedUsers round-trip & deprecated schema preservation

  @Test("prioritizeFollowedUsers round-trips, rolls back on save failure, syncs on update, and resets")
  func prioritizeFollowedUsersEndToEnd() async throws {
    let fixture = try IsolatedSettingsFixture()
    defer { fixture.cleanUp() }

    #expect(fixture.settings.prioritizeFollowedUsers == true)

    // Write + fail save -> rolls back to true, surfaces in pendingChangesDescription, commits on retry.
    fixture.settings.prioritizeFollowedUsers = false
    #expect(fixture.settings.prioritizeFollowedUsers == false)
    fixture.failSave = true
    #expect(!fixture.settings.persistPendingChanges())
    #expect(fixture.settings.persistenceState == .saveFailed)
    #expect(fixture.settings.prioritizeFollowedUsers == true)
    #expect(fixture.settings.pendingChangesDescription.contains("Prioritize Users I Follow: Off"))

    let prioritizeObserverOnRetry = OSAllocatedUnfairLock(initialState: 0)
    let themeObserverOnRetry = OSAllocatedUnfairLock(initialState: 0)
    withObservationTracking {
      _ = fixture.settings.prioritizeFollowedUsers
    } onChange: {
      prioritizeObserverOnRetry.withLock { $0 += 1 }
    }
    withObservationTracking {
      _ = fixture.settings.theme
    } onChange: {
      themeObserverOnRetry.withLock { $0 += 1 }
    }

    fixture.failSave = false
    fixture.settings.retryPersistence()
    #expect(fixture.settings.persistenceState == .ready)
    #expect(fixture.settings.prioritizeFollowedUsers == false)
    #expect(try fixture.storedRow()?.prioritizeFollowedUsers == false)
    #expect(prioritizeObserverOnRetry.withLock { $0 } == 1)
    #expect(themeObserverOnRetry.withLock { $0 } == 0)

    // Discard syncs via updateModelIfChanged and notifies observer.
    fixture.settings.prioritizeFollowedUsers = true
    #expect(fixture.settings.prioritizeFollowedUsers == true)
    let discardNotified = OSAllocatedUnfairLock(initialState: 0)
    withObservationTracking {
      _ = fixture.settings.prioritizeFollowedUsers
    } onChange: {
      discardNotified.withLock { $0 += 1 }
    }
    let resolution = await fixture.settings.resolvePendingChanges(for: fixture.did, decision: .discard)
    #expect(resolution == .resolved)
    #expect(fixture.settings.prioritizeFollowedUsers == false)
    #expect(discardNotified.withLock { $0 } == 1)

    // resetToDefaults restores true.
    fixture.settings.resetToDefaults()
    #expect(fixture.settings.prioritizeFollowedUsers == true)
    #expect(fixture.settings.persistPendingChanges())
    #expect(try fixture.storedRow()?.prioritizeFollowedUsers == true)
  }

  @Test("Deprecated SwiftData properties retain default values on AppSettingsModel for store compatibility")
  func deprecatedModelFieldsRetainDefaults() {
    let model = AppSettingsModel(accountDID: "did:plc:deprecated-schema-check")
    #expect(model.longPressDuration == 0.5)
    #expect(model.shakeToUndo == true)
    #expect(model.showSavedFeedSamples == false)
    #expect(model.mlsMessageRetentionDays == 30)
  }

  // MARK: - Per-Key @Observable Isolation & Fallbacks

  @Test("Per-key @Observable tracking isolates unrelated settings and ignores no-op writes")
  func perKeyObservationIsolation() throws {
    let fixture = try IsolatedSettingsFixture()
    defer { fixture.cleanUp() }

    let themeChanges = OSAllocatedUnfairLock(initialState: 0)
    let letterChanges = OSAllocatedUnfairLock(initialState: 0)
    let altTextChanges = OSAllocatedUnfairLock(initialState: 0)
    let scanChanges = OSAllocatedUnfairLock(initialState: 0)

    withObservationTracking {
      _ = fixture.settings.theme
    } onChange: {
      themeChanges.withLock { $0 += 1 }
    }
    withObservationTracking {
      _ = fixture.settings.letterSpacing
    } onChange: {
      letterChanges.withLock { $0 += 1 }
    }
    withObservationTracking {
      _ = fixture.settings.requireAltText
    } onChange: {
      altTextChanges.withLock { $0 += 1 }
    }
    withObservationTracking {
      _ = fixture.settings.sensitiveContentScanningEnabled
    } onChange: {
      scanChanges.withLock { $0 += 1 }
    }

    // No-op write should neither notify nor schedule a save.
    let savesBeforeNoOp = fixture.scheduledSaves.count
    fixture.settings.theme = fixture.settings.theme
    #expect(themeChanges.withLock { $0 } == 0)
    #expect(fixture.scheduledSaves.count == savesBeforeNoOp)

    // Mutating theme notifies ONLY theme observers.
    fixture.settings.theme = "dark"
    #expect(themeChanges.withLock { $0 } == 1)
    #expect(letterChanges.withLock { $0 } == 0)
    #expect(altTextChanges.withLock { $0 } == 0)
    #expect(scanChanges.withLock { $0 } == 0)

    // Mutating sensitiveContentScanningEnabled notifies ONLY scanning observers.
    fixture.settings.sensitiveContentScanningEnabled = false
    #expect(scanChanges.withLock { $0 } == 1)
    #expect(letterChanges.withLock { $0 } == 0)
    #expect(altTextChanges.withLock { $0 } == 0)

    // resetAppearanceToDefaults notifies changed appearance keys without notifying non-appearance keys.
    fixture.settings.requireAltText = true
    #expect(fixture.settings.persistPendingChanges())

    let appearanceThemeNotified = OSAllocatedUnfairLock(initialState: 0)
    let preservedAltTextNotified = OSAllocatedUnfairLock(initialState: 0)
    withObservationTracking {
      _ = fixture.settings.theme
    } onChange: {
      appearanceThemeNotified.withLock { $0 += 1 }
    }
    withObservationTracking {
      _ = fixture.settings.requireAltText
    } onChange: {
      preservedAltTextNotified.withLock { $0 += 1 }
    }

    fixture.settings.resetAppearanceToDefaults()
    #expect(fixture.settings.theme == "system")
    #expect(fixture.settings.requireAltText == true)
    #expect(appearanceThemeNotified.withLock { $0 } == 1)
    #expect(preservedAltTextNotified.withLock { $0 } == 0)
  }

  @Test("Font and theme settings fall back to UserDefaults before SwiftData model loads")
  func userDefaultsFallbackBeforeModelLoads() {
    let suiteName = "blue.catbird.tests.fallback.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let did = "did:plc:fallback-test"
    defaults.set("dark", forKey: AppSettingsModel.scopedKey("theme", accountDID: did))
    defaults.set("black", forKey: AppSettingsModel.scopedKey("darkThemeMode", accountDID: did))
    defaults.set("lavender", forKey: AppSettingsModel.scopedKey("accentColor", accountDID: did))
    defaults.set("serif", forKey: AppSettingsModel.scopedKey("fontStyle", accountDID: did))
    defaults.set("large", forKey: AppSettingsModel.scopedKey("fontSize", accountDID: did))
    defaults.set("relaxed", forKey: AppSettingsModel.scopedKey("lineSpacing", accountDID: did))
    defaults.set("loose", forKey: AppSettingsModel.scopedKey("letterSpacing", accountDID: did))
    defaults.set(false, forKey: AppSettingsModel.scopedKey("dynamicTypeEnabled", accountDID: did))
    defaults.set("xxLarge", forKey: AppSettingsModel.scopedKey("maxDynamicTypeSize", accountDID: did))
    defaults.set(false, forKey: AppSettingsModel.scopedKey("useWebViewEmbeds", accountDID: did))

    let settings = AppSettings()
    settings.persistence.standardDefaults = defaults
    settings.persistence.sharedDefaults = defaults
    settings.configure(accountDID: did)

    #expect(settings.theme == "dark")
    #expect(settings.darkThemeMode == "black")
    #expect(settings.accentColor == "lavender")
    #expect(settings.fontStyle == "serif")
    #expect(settings.fontSize == "large")
    #expect(settings.lineSpacing == "relaxed")
    #expect(settings.letterSpacing == "loose")
    #expect(settings.dynamicTypeEnabled == false)
    #expect(settings.maxDynamicTypeSize == "xxLarge")
    #expect(settings.useWebViewEmbeds == false)
  }

  @Test("EnvironmentValues.@Entry appSettings exposes a stable default and accepts overrides")
  func environmentEntryBehavior() {
    let first = EnvironmentValues().appSettings
    let second = EnvironmentValues().appSettings
    #expect(first === second)

    var env = EnvironmentValues()
    let custom = AppSettings()
    env.appSettings = custom
    #expect(env.appSettings === custom)
  }
}

@MainActor
private final class IsolatedSettingsFixture {
  let container: ModelContainer
  let context: ModelContext
  let settings = AppSettings()
  let did = "did:plc:macro-settings-\(UUID().uuidString)"
  let suiteName = "blue.catbird.tests.macroSettings.\(UUID().uuidString)"
  let defaults: UserDefaults
  var failSave = false
  var scheduledSaves: [() -> Void] = []
  private let savedGlobalDefaults: [(UserDefaults, String, Any?)]

  init() throws {
    defaults = UserDefaults(suiteName: suiteName)!
    let group = AppSettingsModel.sharedDefaults()
    savedGlobalDefaults = [
      (.standard, "theme", UserDefaults.standard.object(forKey: "theme")),
      (.standard, "darkThemeMode", UserDefaults.standard.object(forKey: "darkThemeMode")),
      (group, "theme", group.object(forKey: "theme")),
      (group, "darkThemeMode", group.object(forKey: "darkThemeMode")),
    ]
    let config = ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
    container = try ModelContainer(for: AppSettingsModel.self, configurations: config)
    context = ModelContext(container)
    context.autosaveEnabled = false

    let row = AppSettingsModel(accountDID: did)
    context.insert(row)
    try context.save()

    settings.persistence = .init(
      fetch: { context, did in
        let id = AppSettingsModel.settingsId(for: did)
        return try context.fetch(
          FetchDescriptor<AppSettingsModel>(predicate: #Predicate { $0.id == id })
        ).first
      },
      save: { [weak self] context in
        guard let self, !self.failSave else {
          throw CocoaError(.persistentStoreOperation)
        }
        try context.save()
      },
      isActiveAccount: { [weak self] did, owner in
        guard let self else { return false }
        return self.did == did && self.settings === owner
      },
      scheduleSave: { [weak self] action in
        self?.scheduledSaves.append(action)
        return nil
      },
      standardDefaults: defaults,
      sharedDefaults: defaults
    )
    settings.initialize(with: context, accountDID: did)
  }

  func storedRow() throws -> AppSettingsModel? {
    let id = AppSettingsModel.settingsId(for: did)
    return try ModelContext(container).fetch(
      FetchDescriptor<AppSettingsModel>(predicate: #Predicate { $0.id == id })
    ).first
  }

  func cleanUp() {
    defaults.removePersistentDomain(forName: suiteName)
    for (store, key, value) in savedGlobalDefaults {
      if let value {
        store.set(value, forKey: key)
      } else {
        store.removeObject(forKey: key)
      }
    }
  }
}
