import CatbirdMacros
import CatbirdMacrosPlugin
import Foundation
import Observation
import os
import SwiftSyntaxMacros
import SwiftSyntaxMacrosTestSupport
import XCTest

private let testMacros: [String: Macro.Type] = [
  "AppSettingsSchema": AppSettingsSchemaMacro.self,
  "AppSettingsSync": AppSettingsSyncMacro.self,
  "TrackedSetting": TrackedSettingMacro.self,
]

final class AppSettingsMacrosTests: XCTestCase {
  func testTrackedSettingDefaultExpansion() {
    assertMacroExpansion(
      """
      extension AppSettings {
          @TrackedSetting var requireAltText: Bool
      }
      """,
      expandedSource: """
        extension AppSettings {
            var requireAltText: Bool {
                get {
                    getSetting(\\.requireAltText, \\.requireAltText, default: defaults.requireAltText)
                }
                set {
                    setSetting(\\.requireAltText, \\.requireAltText, newValue, default: defaults.requireAltText)
                }
            }
        }
        """,
      macros: testMacros
    )
  }

  func testTrackedSettingFontFallbackAndAlwaysSaveExpansion() {
    assertMacroExpansion(
      """
      extension AppSettings {
          @TrackedSetting(fallback: .font) var letterSpacing: String
          @TrackedSetting(fallback: .accentColor) var accentColor: String
          @TrackedSetting(alwaysSave: true) var hideNonPreferredLanguages: Bool
      }
      """,
      expandedSource: """
        extension AppSettings {
            var letterSpacing: String {
                get {
                    getSetting(\\.letterSpacing, \\.letterSpacing, default: loadFontSettingsFromUserDefaults().letterSpacing)
                }
                set {
                    setSetting(\\.letterSpacing, \\.letterSpacing, newValue, default: loadFontSettingsFromUserDefaults().letterSpacing)
                }
            }
            var accentColor: String {
                get {
                    getSetting(\\.accentColor, \\.accentColor, default: loadAccentColorFromUserDefaults())
                }
                set {
                    setSetting(\\.accentColor, \\.accentColor, newValue, default: defaults.accentColor)
                }
            }
            var hideNonPreferredLanguages: Bool {
                get {
                    getSetting(\\.hideNonPreferredLanguages, \\.hideNonPreferredLanguages, default: defaults.hideNonPreferredLanguages)
                }
                set {
                    setSetting(\\.hideNonPreferredLanguages, \\.hideNonPreferredLanguages, newValue, default: defaults.hideNonPreferredLanguages, alwaysSave: true)
                }
            }
        }
        """,
      macros: testMacros
    )
  }

  func testAppSettingsSyncExpansion() {
    assertMacroExpansion(
      """
      @AppSettingsSync(modelType: DemoModel.self, untrackedSyncKeys: ["externalMediaConsents"])
      extension DemoSettings {
          @TrackedSetting var theme: String
          @TrackedSetting var mlsMessageRetentionDays: Int
      }
      """,
      expandedSource: """
        extension DemoSettings {
            var theme: String {
                get {
                    getSetting(\\.theme, \\.theme, default: defaults.theme)
                }
                set {
                    setSetting(\\.theme, \\.theme, newValue, default: defaults.theme)
                }
            }
            var mlsMessageRetentionDays: Int {
                get {
                    getSetting(\\.mlsMessageRetentionDays, \\.mlsMessageRetentionDays, default: defaults.mlsMessageRetentionDays)
                }
                set {
                    setSetting(\\.mlsMessageRetentionDays, \\.mlsMessageRetentionDays, newValue, default: defaults.mlsMessageRetentionDays)
                }
            }

            fileprivate func updateModelIfChanged(from source: DemoModel, into target: DemoModel) {
                func sync<T: Equatable>(
                    _ keyPath: KeyPath<DemoSettings, T>,
                    _ modelKeyPath: ReferenceWritableKeyPath<DemoModel, T>
                ) {
                    if target[keyPath: modelKeyPath] != source[keyPath: modelKeyPath] {
                        withMutation(keyPath: keyPath) {
                            target[keyPath: modelKeyPath] = source[keyPath: modelKeyPath]
                        }
                    }
                }
                sync(\\.theme, \\.theme)
                sync(\\.mlsMessageRetentionDays, \\.mlsMessageRetentionDays)
                if target.externalMediaConsents != source.externalMediaConsents {
                    target.externalMediaConsents = source.externalMediaConsents
                }
            }
        }
        """,
      macros: testMacros
    )
  }

  func testAppSettingsSchemaExpansion() {
    assertMacroExpansion(
      """
      @AppSettingsSchema(
          appearanceKeys: ["theme", "letterSpacing"],
          unscopedMigrationKeys: ["appLanguage"],
          ignoredKeys: ["id"],
          computedStringArrayDefaults: ["contentLanguages": ["en"]],
          hasCustomHooks: true
      )
      final class DemoModel {
          var id: String = ""
          var theme: String = "system"
          var letterSpacing: String = "normal"
          var sensitiveContentScanningEnabled: Bool = true
          var appLanguage: String = "system"
          var mlsMessageRetentionDays: Int = 30
          private var _contentLanguagesString: String = "en"
          var contentLanguages: [String] {
              get { _contentLanguagesString.split(separator: ",").map(String.init) }
              set { _contentLanguagesString = newValue.joined(separator: ",") }
          }
      }
      """,
      expandedSource: """
        final class DemoModel {
            var id: String = ""
            var theme: String = "system"
            var letterSpacing: String = "normal"
            var sensitiveContentScanningEnabled: Bool = true
            var appLanguage: String = "system"
            var mlsMessageRetentionDays: Int = 30
            private var _contentLanguagesString: String = "en"
            var contentLanguages: [String] {
                get { _contentLanguagesString.split(separator: ",").map(String.init) }
                set { _contentLanguagesString = newValue.joined(separator: ",") }
            }

            static func copySettings(
                from source: DemoModel,
                to target: DemoModel,
                changedFrom baseline: DemoModel? = nil
            ) {
                if baseline?.theme != source.theme {
                    target.theme = source.theme
                }
                if baseline?.letterSpacing != source.letterSpacing {
                    target.letterSpacing = source.letterSpacing
                }
                if baseline?.sensitiveContentScanningEnabled != source.sensitiveContentScanningEnabled {
                    target.sensitiveContentScanningEnabled = source.sensitiveContentScanningEnabled
                }
                if baseline?.appLanguage != source.appLanguage {
                    target.appLanguage = source.appLanguage
                }
                if baseline?.mlsMessageRetentionDays != source.mlsMessageRetentionDays {
                    target.mlsMessageRetentionDays = source.mlsMessageRetentionDays
                }
                if baseline?.contentLanguages != source.contentLanguages {
                    target.contentLanguages = source.contentLanguages
                }
                copyCustomSettings(from: source, to: target, changedFrom: baseline)
            }

            func migrateFromUserDefaults(
                accountDID: String? = nil,
                includeLegacyFallback: Bool = true,
                writeWidgetBackup: Bool = true,
                defaults: UserDefaults = .standard
            ) {
                if let value = Self.stringValue(for: "theme", accountDID: accountDID, defaults: defaults, includeLegacyFallback: includeLegacyFallback) {
                    theme = value
                }
                if let value = Self.stringValue(for: "letterSpacing", accountDID: accountDID, defaults: defaults, includeLegacyFallback: includeLegacyFallback) {
                    letterSpacing = value
                }
                if let value = Self.boolValue(for: "sensitiveContentScanningEnabled", accountDID: accountDID, defaults: defaults, includeLegacyFallback: includeLegacyFallback) {
                    sensitiveContentScanningEnabled = value
                }
                if let value = defaults.string(forKey: "appLanguage") {
                    appLanguage = value
                }
                if let value = Self.intValue(for: "mlsMessageRetentionDays", accountDID: accountDID, defaults: defaults, includeLegacyFallback: includeLegacyFallback) {
                    mlsMessageRetentionDays = value
                }
                if let value = Self.stringArrayValue(for: "contentLanguages", accountDID: accountDID, defaults: defaults, includeLegacyFallback: includeLegacyFallback) {
                    contentLanguages = value
                }
                migrateCustomSettingsFromUserDefaults(
                    accountDID: accountDID,
                    includeLegacyFallback: includeLegacyFallback,
                    writeWidgetBackup: writeWidgetBackup,
                    defaults: defaults
                )
            }

            func resetAppearanceToDefaults() {
                theme = "system"
                letterSpacing = "normal"
            }

            func resetToDefaults() {
                theme = "system"
                letterSpacing = "normal"
                sensitiveContentScanningEnabled = true
                appLanguage = "system"
                mlsMessageRetentionDays = 30
                contentLanguages = ["en"]
                resetCustomSettingsToDefaults()
            }
        }

        protocol DemoModelSchemaProtocol: AnyObject {
            var theme: String {
                get
                set
            }
            var letterSpacing: String {
                get
                set
            }
            var sensitiveContentScanningEnabled: Bool {
                get
                set
            }
            var appLanguage: String {
                get
                set
            }
            var mlsMessageRetentionDays: Int {
                get
                set
            }
            var contentLanguages: [String] {
                get
                set
            }
        }
        """,
      macros: testMacros
    )
  }

  func testAppSettingsSchemaRejectsUnknownAppearanceKey() {
    assertMacroExpansion(
      """
      @AppSettingsSchema(appearanceKeys: ["nonExistent"])
      final class BadModel {
          var theme: String = "system"
      }
      """,
      expandedSource: """
        final class BadModel {
            var theme: String = "system"
        }
        """,
      diagnostics: [
        DiagnosticSpec(
          message: "Appearance key 'nonExistent' does not match any setting property on BadModel.",
          line: 1,
          column: 1
        )
      ],
      macros: testMacros
    )
  }

  func testTrackedSettingRejectsLetProperty() {
    assertMacroExpansion(
      """
      extension AppSettings {
          @TrackedSetting let theme: String
      }
      """,
      expandedSource: """
        extension AppSettings {
            let theme: String
        }
        """,
      diagnostics: [
        DiagnosticSpec(
          message: "@TrackedSetting can only be applied to a 'var' property.",
          line: 2,
          column: 5
        )
      ],
      macros: testMacros
    )
  }

  func testAppSettingsSchemaRejectsUnsupportedStoredType() {
    assertMacroExpansion(
      """
      @AppSettingsSchema
      final class BadTypeModel {
          var customDict: [String: String] = [:]
      }
      """,
      expandedSource: """
        final class BadTypeModel {
            var customDict: [String: String] = [:]
        }
        """,
      diagnostics: [
        DiagnosticSpec(
          message: "Unsupported setting type '[String: String]' for 'customDict'. Supported types: String, Bool, Double, Int, [String]. Add custom properties to ignoredKeys.",
          line: 3,
          column: 21
        )
      ],
      macros: testMacros
    )
  }

  func testTrackedSettingRejectsExistingAccessors() {
    assertMacroExpansion(
      """
      extension AppSettings {
          @TrackedSetting var theme: String {
              get { "system" }
              set {}
          }
      }
      """,
      expandedSource: """
        extension AppSettings {
            var theme: String {
                get { "system" }
                set {}
            }
        }
        """,
      diagnostics: [
        DiagnosticSpec(
          message: "@TrackedSetting cannot be applied to a property that already defines accessors.",
          line: 2,
          column: 5
        )
      ],
      macros: testMacros
    )
  }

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
