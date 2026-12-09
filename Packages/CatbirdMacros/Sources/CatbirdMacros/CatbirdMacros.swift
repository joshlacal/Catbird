import Foundation

/// Fallback source used by `@TrackedSetting` when `settingsModel` has not yet been loaded.
public enum TrackedSettingFallback: Sendable {
  /// Reads the default value from `defaults.<property>`.
  case modelDefault
  /// Reads the fallback value from `loadThemeSettingsFromUserDefaults().<property>`.
  case theme
  /// Reads the fallback value from `loadAccentColorFromUserDefaults()` on get and `defaults.accentColor` on set.
  case accentColor
  /// Reads the fallback value from `loadFontSettingsFromUserDefaults().<property>`.
  case font
  /// Reads the fallback value from `loadWebViewSettingsFromUserDefaults().<property>`.
  case webView
}

/// JSON coding backend used by `@CachedJSON`.
public enum CachedJSONCodingBackend: Sendable {
  /// Uses Petrel's shared `JSONCoders.decode` / `JSONCoders.encode` (requires `import Petrel`).
  case petrel
  /// Uses `CachedJSONFoundationCoders` (lock-guarded shared Foundation `JSONDecoder` / `JSONEncoder`).
  case foundation
}

/// Generates `copySettings`, `migrateFromUserDefaults`, `resetAppearanceToDefaults`,
/// `resetToDefaults`, and a sibling `<Type>SchemaProtocol` from the stored settings properties
/// on a SwiftData `@Model` class without attaching conflicting accessor macros to stored vars.
@attached(
  member,
  names: named(copySettings),
  named(migrateFromUserDefaults),
  named(resetAppearanceToDefaults),
  named(resetToDefaults)
)
@attached(peer, names: suffixed(SchemaProtocol))
public macro AppSettingsSchema(
  appearanceKeys: [String] = [],
  unscopedMigrationKeys: [String] = [],
  ignoredKeys: [String] = [],
  computedStringArrayDefaults: [String: [String]] = [:],
  hasCustomHooks: Bool = false
) = #externalMacro(module: "CatbirdMacrosPlugin", type: "AppSettingsSchemaMacro")

/// Generates `updateModelIfChanged(from:into:)` on an `AppSettings` extension (or class)
/// by scanning all `@TrackedSetting` properties declared in that body.
@attached(member, names: named(updateModelIfChanged))
public macro AppSettingsSync<Model>(
  modelType: Model.Type,
  untrackedSyncKeys: [String] = []
) = #externalMacro(module: "CatbirdMacrosPlugin", type: "AppSettingsSyncMacro")

/// Synthesizes per-key `@Observable`-tracked getter and setter accessors delegating to
/// `getSetting` / `setSetting` on `AppSettings`.
@attached(accessor, names: named(get), named(set))
public macro TrackedSetting(
  fallback: TrackedSettingFallback = .modelDefault,
  alwaysSave: Bool = false
) = #externalMacro(module: "CatbirdMacrosPlugin", type: "TrackedSettingMacro")

/// Synthesizes a sibling computed property and `OSAllocatedUnfairLock`-backed decode cache
/// for a non-optional JSON-encoded `String` column (composes cleanly with SwiftData `@Model`).
@attached(peer, names: arbitrary)
public macro CachedJSON<T: Codable & Sendable>(
  _ type: T.Type,
  as propertyName: String? = nil,
  default defaultValue: T,
  emptyJSON: String = "[]",
  coder: CachedJSONCodingBackend = .petrel
) = #externalMacro(module: "CatbirdMacrosPlugin", type: "CachedJSONMacro")

/// Synthesizes a sibling computed property and `OSAllocatedUnfairLock`-backed decode cache
/// for an optional JSON-encoded `String` column (composes cleanly with SwiftData `@Model`).
@attached(peer, names: arbitrary)
public macro CachedJSON<T: Codable & Sendable>(
  _ type: T?.Type,
  as propertyName: String? = nil,
  emptyJSON: String = "{}",
  coder: CachedJSONCodingBackend = .petrel
) = #externalMacro(module: "CatbirdMacrosPlugin", type: "CachedJSONMacro")
