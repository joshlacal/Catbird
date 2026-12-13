import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

public struct AppSettingsSchemaMacro: MemberMacro, PeerMacro {
  enum SettingKind {
    case string
    case bool
    case double
    case int
    case stringArray

    var typeDescription: String {
      switch self {
      case .string: return "String"
      case .bool: return "Bool"
      case .double: return "Double"
      case .int: return "Int"
      case .stringArray: return "[String]"
      }
    }

    var scopedHelperName: String {
      switch self {
      case .string: return "stringValue"
      case .bool: return "boolValue"
      case .double: return "doubleValue"
      case .int: return "intValue"
      case .stringArray: return "stringArrayValue"
      }
    }
  }

  struct SettingDescriptor {
    let name: String
    let kind: SettingKind
    let defaultExpr: String
  }

  struct ParsedConfig {
    let typeName: String
    let accessPrefix: String
    let settings: [SettingDescriptor]
    let appearanceKeys: Set<String>
    let unscopedMigrationKeys: Set<String>
    let hasCustomHooks: Bool
  }

  public static func expansion(
    of node: AttributeSyntax,
    providingMembersOf declaration: some DeclGroupSyntax,
    conformingTo protocols: [TypeSyntax],
    in context: some MacroExpansionContext
  ) throws -> [DeclSyntax] {
    guard let config = parseConfig(
      attribute: node,
      declaration: declaration,
      emitDiagnostics: true,
      in: context
    ) else {
      return []
    }

    return [
      makeCopySettingsMember(config: config),
      makeMigrateFromUserDefaultsMember(config: config),
      makeResetAppearanceMember(config: config),
      makeResetToDefaultsMember(config: config)
    ]
  }

  public static func expansion(
    of node: AttributeSyntax,
    providingPeersOf declaration: some DeclSyntaxProtocol,
    in context: some MacroExpansionContext
  ) throws -> [DeclSyntax] {
    guard let declGroup = declaration.asProtocol(DeclGroupSyntax.self),
      let config = parseConfig(
        attribute: node,
        declaration: declGroup,
        emitDiagnostics: false,
        in: context
      )
    else {
      return []
    }

    let requirements = config.settings
      .map { "var \($0.name): \($0.kind.typeDescription) { get set }" }
      .joined(separator: "\n")

    let proto: DeclSyntax = """
      \(raw: config.accessPrefix)protocol \(raw: config.typeName)SchemaProtocol: AnyObject {
      \(raw: indent(requirements, spaces: 4))
      }
      """
    return [proto]
  }

  private static func makeCopySettingsMember(config: ParsedConfig) -> DeclSyntax {
    var copyLines = config.settings.map { setting in
      """
      if baseline?.\(setting.name) != source.\(setting.name) {
          target.\(setting.name) = source.\(setting.name)
      }
      """
    }
    if config.hasCustomHooks {
      copyLines.append("copyCustomSettings(from: source, to: target, changedFrom: baseline)")
    }
    let copyBody = copyLines.joined(separator: "\n")
    return """
      \(raw: config.accessPrefix)static func copySettings(
          from source: \(raw: config.typeName),
          to target: \(raw: config.typeName),
          changedFrom baseline: \(raw: config.typeName)? = nil
      ) {
      \(raw: indent(copyBody, spaces: 4))
      }
      """
  }

  private static func makeMigrateFromUserDefaultsMember(config: ParsedConfig) -> DeclSyntax {
    var migrateLines = config.settings.map { setting in
      migrationLine(for: setting, isUnscoped: config.unscopedMigrationKeys.contains(setting.name))
    }
    if config.hasCustomHooks {
      migrateLines.append(
        """
        migrateCustomSettingsFromUserDefaults(
            accountDID: accountDID,
            includeLegacyFallback: includeLegacyFallback,
            writeWidgetBackup: writeWidgetBackup,
            defaults: defaults
        )
        """
      )
    }
    let migrateBody = migrateLines.joined(separator: "\n")
    return """
      \(raw: config.accessPrefix)func migrateFromUserDefaults(
          accountDID: String? = nil,
          includeLegacyFallback: Bool = true,
          writeWidgetBackup: Bool = true,
          defaults: UserDefaults = .standard
      ) {
      \(raw: indent(migrateBody, spaces: 4))
      }
      """
  }

  private static func migrationLine(for setting: SettingDescriptor, isUnscoped: Bool) -> String {
    guard isUnscoped else {
      let helper = setting.kind.scopedHelperName
      let args = "for: \"\(setting.name)\", accountDID: accountDID, defaults: defaults, includeLegacyFallback: includeLegacyFallback"
      return "if let value = Self.\(helper)(\(args)) { \(setting.name) = value }"
    }

    switch setting.kind {
    case .string:
      return "if let value = defaults.string(forKey: \"\(setting.name)\") { \(setting.name) = value }"
    case .bool:
      return "if defaults.object(forKey: \"\(setting.name)\") != nil { \(setting.name) = defaults.bool(forKey: \"\(setting.name)\") }"
    case .double:
      return "if defaults.object(forKey: \"\(setting.name)\") != nil { \(setting.name) = defaults.double(forKey: \"\(setting.name)\") }"
    case .int:
      return "if defaults.object(forKey: \"\(setting.name)\") != nil { \(setting.name) = defaults.integer(forKey: \"\(setting.name)\") }"
    case .stringArray:
      return "if let value = defaults.stringArray(forKey: \"\(setting.name)\") { \(setting.name) = value }"
    }
  }

  private static func makeResetAppearanceMember(config: ParsedConfig) -> DeclSyntax {
    let appearanceLines = config.settings
      .filter { config.appearanceKeys.contains($0.name) }
      .map { "\($0.name) = \($0.defaultExpr)" }
      .joined(separator: "\n")
    return """
      \(raw: config.accessPrefix)func resetAppearanceToDefaults() {
      \(raw: indent(appearanceLines, spaces: 4))
      }
      """
  }

  private static func makeResetToDefaultsMember(config: ParsedConfig) -> DeclSyntax {
    var resetLines = config.settings.map { "\($0.name) = \($0.defaultExpr)" }
    if config.hasCustomHooks {
      resetLines.append("resetCustomSettingsToDefaults()")
    }
    let resetBody = resetLines.joined(separator: "\n")
    return """
      \(raw: config.accessPrefix)func resetToDefaults() {
      \(raw: indent(resetBody, spaces: 4))
      }
      """
  }

  static func indent(_ text: String, spaces: Int) -> String {
    guard !text.isEmpty else { return "" }
    let pad = String(repeating: " ", count: spaces)
    return text
      .split(separator: "\n", omittingEmptySubsequences: false)
      .map { $0.isEmpty ? "" : pad + $0 }
      .joined(separator: "\n")
  }
}
