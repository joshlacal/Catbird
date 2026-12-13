import CatbirdMacros
import Foundation
import Observation
import XCTest
import os

final class AppSettingsMacrosRuntimeTests: XCTestCase {
  func testRuntimeSchemaAndObservableIntegration() {
    let model = RuntimeFixtureModel()
    let settings = RuntimeFixtureSettings(model: model)

    let themeNotified = OSAllocatedUnfairLock(initialState: 0)
    let retentionNotified = OSAllocatedUnfairLock(initialState: 0)

    withObservationTracking {
      _ = settings.theme
    } onChange: {
      themeNotified.withLock { $0 += 1 }
    }

    withObservationTracking {
      _ = settings.mlsMessageRetentionDays
    } onChange: {
      retentionNotified.withLock { $0 += 1 }
    }

    settings.mlsMessageRetentionDays = 14
    XCTAssertEqual(settings.mlsMessageRetentionDays, 14)
    XCTAssertEqual(model.mlsMessageRetentionDays, 14)
    XCTAssertEqual(retentionNotified.withLock { $0 }, 1)
    XCTAssertEqual(themeNotified.withLock { $0 }, 0)

    settings.letterSpacing = "loose"
    settings.sensitiveContentScanningEnabled = false
    model.resetToDefaults()
    XCTAssertEqual(model.letterSpacing, "normal")
    XCTAssertEqual(model.sensitiveContentScanningEnabled, true)
    XCTAssertEqual(model.mlsMessageRetentionDays, 30)
  }
}

// MARK: - Runtime Compilation Fixture

@AppSettingsSchema(
  appearanceKeys: ["theme", "letterSpacing"],
  unscopedMigrationKeys: ["appLanguage"],
  ignoredKeys: ["id"]
)
private final class RuntimeFixtureModel {
  static func stringValue(
    for baseKey: String, accountDID: String?, defaults: UserDefaults, includeLegacyFallback: Bool
  ) -> String? {
    defaults.string(forKey: baseKey)
  }

  static func boolValue(
    for baseKey: String, accountDID: String?, defaults: UserDefaults, includeLegacyFallback: Bool
  ) -> Bool? {
    defaults.object(forKey: baseKey) != nil ? defaults.bool(forKey: baseKey) : nil
  }

  static func intValue(
    for baseKey: String, accountDID: String?, defaults: UserDefaults, includeLegacyFallback: Bool
  ) -> Int? {
    defaults.object(forKey: baseKey) != nil ? defaults.integer(forKey: baseKey) : nil
  }

  var id: String = ""
  var theme: String = "system"
  var letterSpacing: String = "normal"
  var sensitiveContentScanningEnabled: Bool = true
  var appLanguage: String = "system"
  var mlsMessageRetentionDays: Int = 30
}

@Observable
private final class RuntimeFixtureSettings {
  @ObservationIgnored private var settingsModel: RuntimeFixtureModel?
  private var settingsModelRevision: UInt64 = 0
  @ObservationIgnored private var defaults = RuntimeFixtureModel()
  @ObservationIgnored var saveCount = 0

  init(model: RuntimeFixtureModel) {
    self.settingsModel = model
  }

  private func getSetting<T>(
    _ keyPath: KeyPath<RuntimeFixtureSettings, T>,
    _ modelKeyPath: KeyPath<RuntimeFixtureModel, T>,
    default defaultValue: @autoclosure () -> T
  ) -> T {
    access(keyPath: keyPath)
    access(keyPath: \.settingsModelRevision)
    return settingsModel?[keyPath: modelKeyPath] ?? defaultValue()
  }

  private func setSetting<T: Equatable>(
    _ keyPath: KeyPath<RuntimeFixtureSettings, T>,
    _ modelKeyPath: ReferenceWritableKeyPath<RuntimeFixtureModel, T>,
    _ newValue: T,
    default defaultValue: @autoclosure () -> T,
    alwaysSave: Bool = false
  ) {
    let current = settingsModel?[keyPath: modelKeyPath] ?? defaultValue()
    if current != newValue {
      withMutation(keyPath: keyPath) {
        settingsModel?[keyPath: modelKeyPath] = newValue
      }
    } else if !alwaysSave {
      return
    }
    saveCount += 1
  }
}

@AppSettingsSync(modelType: RuntimeFixtureModel.self)
extension RuntimeFixtureSettings: RuntimeFixtureModelSchemaProtocol {
  @TrackedSetting var theme: String
  @TrackedSetting var letterSpacing: String
  @TrackedSetting var sensitiveContentScanningEnabled: Bool
  @TrackedSetting var appLanguage: String
  @TrackedSetting var mlsMessageRetentionDays: Int
}
