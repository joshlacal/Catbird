import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

public struct AppSettingsSchemaMacro: MemberMacro, PeerMacro {
  private enum SettingKind {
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

  private struct SettingDescriptor {
    let name: String
    let kind: SettingKind
    let defaultExpr: String
  }

  private struct ParsedConfig {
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

    var members: [DeclSyntax] = []

    // 1. copySettings(from:to:changedFrom:)
    var copyLines: [String] = []
    for setting in config.settings {
      copyLines.append(
        """
        if baseline?.\(setting.name) != source.\(setting.name) {
            target.\(setting.name) = source.\(setting.name)
        }
        """
      )
    }
    if config.hasCustomHooks {
      copyLines.append("copyCustomSettings(from: source, to: target, changedFrom: baseline)")
    }
    let copyBody = copyLines.joined(separator: "\n")
    members.append(
      """
      \(raw: config.accessPrefix)static func copySettings(
          from source: \(raw: config.typeName),
          to target: \(raw: config.typeName),
          changedFrom baseline: \(raw: config.typeName)? = nil
      ) {
      \(raw: indent(copyBody, spaces: 4))
      }
      """
    )

    // 2. migrateFromUserDefaults(...)
    var migrateLines: [String] = []
    for setting in config.settings {
      if config.unscopedMigrationKeys.contains(setting.name) {
        switch setting.kind {
        case .string:
          migrateLines.append(
            "if let value = defaults.string(forKey: \"\(setting.name)\") { \(setting.name) = value }"
          )
        case .bool:
          migrateLines.append(
            "if defaults.object(forKey: \"\(setting.name)\") != nil { \(setting.name) = defaults.bool(forKey: \"\(setting.name)\") }"
          )
        case .double:
          migrateLines.append(
            "if defaults.object(forKey: \"\(setting.name)\") != nil { \(setting.name) = defaults.double(forKey: \"\(setting.name)\") }"
          )
        case .int:
          migrateLines.append(
            "if defaults.object(forKey: \"\(setting.name)\") != nil { \(setting.name) = defaults.integer(forKey: \"\(setting.name)\") }"
          )
        case .stringArray:
          migrateLines.append(
            "if let value = defaults.stringArray(forKey: \"\(setting.name)\") { \(setting.name) = value }"
          )
        }
      } else {
        migrateLines.append(
          "if let value = Self.\(setting.kind.scopedHelperName)(for: \"\(setting.name)\", accountDID: accountDID, defaults: defaults, includeLegacyFallback: includeLegacyFallback) { \(setting.name) = value }"
        )
      }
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
    members.append(
      """
      \(raw: config.accessPrefix)func migrateFromUserDefaults(
          accountDID: String? = nil,
          includeLegacyFallback: Bool = true,
          writeWidgetBackup: Bool = true,
          defaults: UserDefaults = .standard
      ) {
      \(raw: indent(migrateBody, spaces: 4))
      }
      """
    )

    // 3. resetAppearanceToDefaults()
    let appearanceLines = config.settings
      .filter { config.appearanceKeys.contains($0.name) }
      .map { "\($0.name) = \($0.defaultExpr)" }
      .joined(separator: "\n")
    members.append(
      """
      \(raw: config.accessPrefix)func resetAppearanceToDefaults() {
      \(raw: indent(appearanceLines, spaces: 4))
      }
      """
    )

    // 4. resetToDefaults()
    var resetLines = config.settings.map { "\($0.name) = \($0.defaultExpr)" }
    if config.hasCustomHooks {
      resetLines.append("resetCustomSettingsToDefaults()")
    }
    let resetBody = resetLines.joined(separator: "\n")
    members.append(
      """
      \(raw: config.accessPrefix)func resetToDefaults() {
      \(raw: indent(resetBody, spaces: 4))
      }
      """
    )

    return members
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

  private static func parseConfig(
    attribute: AttributeSyntax,
    declaration: some DeclGroupSyntax,
    emitDiagnostics: Bool,
    in context: some MacroExpansionContext
  ) -> ParsedConfig? {
    let typeName: String
    let modifiers: DeclModifierListSyntax
    if let classDecl = declaration.as(ClassDeclSyntax.self) {
      typeName = classDecl.name.text
      modifiers = classDecl.modifiers
    } else if let structDecl = declaration.as(StructDeclSyntax.self) {
      typeName = structDecl.name.text
      modifiers = structDecl.modifiers
    } else {
      if emitDiagnostics {
        emitMacroError(
          "@AppSettingsSchema can only be applied to a class or struct.",
          id: "schema-invalid-target",
          at: attribute,
          in: context
        )
      }
      return nil
    }

    let accessPrefix = modifiers.contains(where: { $0.name.tokenKind == .keyword(.public) })
      ? "public "
      : ""

    var appearanceKeysList: [String] = []
    var unscopedMigrationKeysList: [String] = []
    var ignoredKeys: Set<String> = []
    var computedStringArrayDefaults: [String: String] = [:]
    var hasCustomHooks = false

    if let arguments = attribute.arguments?.as(LabeledExprListSyntax.self) {
      for arg in arguments {
        let label = arg.label?.text
        switch label {
        case "appearanceKeys":
          guard let values = parseStringArray(arg.expression) else {
            if emitDiagnostics {
              emitMacroError(
                "'appearanceKeys' must be an array of string literals.",
                id: "schema-invalid-appearance-keys",
                at: arg.expression,
                in: context
              )
            }
            return nil
          }
          appearanceKeysList = values

        case "unscopedMigrationKeys":
          guard let values = parseStringArray(arg.expression) else {
            if emitDiagnostics {
              emitMacroError(
                "'unscopedMigrationKeys' must be an array of string literals.",
                id: "schema-invalid-unscoped-keys",
                at: arg.expression,
                in: context
              )
            }
            return nil
          }
          unscopedMigrationKeysList = values

        case "ignoredKeys":
          guard let values = parseStringArray(arg.expression) else {
            if emitDiagnostics {
              emitMacroError(
                "'ignoredKeys' must be an array of string literals.",
                id: "schema-invalid-ignored-keys",
                at: arg.expression,
                in: context
              )
            }
            return nil
          }
          ignoredKeys = Set(values)

        case "computedStringArrayDefaults":
          guard let dict = parseStringToExprDictionary(arg.expression) else {
            if emitDiagnostics {
              emitMacroError(
                "'computedStringArrayDefaults' must be a dictionary literal mapping string keys to array expressions.",
                id: "schema-invalid-computed-defaults",
                at: arg.expression,
                in: context
              )
            }
            return nil
          }
          computedStringArrayDefaults = dict

        case "hasCustomHooks":
          guard let boolLit = arg.expression.as(BooleanLiteralExprSyntax.self) else {
            if emitDiagnostics {
              emitMacroError(
                "'hasCustomHooks' must be a boolean literal.",
                id: "schema-invalid-custom-hooks",
                at: arg.expression,
                in: context
              )
            }
            return nil
          }
          hasCustomHooks = boolLit.literal.tokenKind == .keyword(.true)

        default:
          break
        }
      }
    }

    var settings: [SettingDescriptor] = []
    var seenNames: Set<String> = []

    for member in declaration.memberBlock.members {
      guard let varDecl = member.decl.as(VariableDeclSyntax.self) else { continue }
      guard varDecl.bindingSpecifier.tokenKind == .keyword(.var) else { continue }

      let isSkippedModifier = varDecl.modifiers.contains { modifier in
        switch modifier.name.tokenKind {
        case .keyword(.static), .keyword(.class), .keyword(.private), .keyword(.fileprivate):
          return true
        default:
          return false
        }
      }
      if isSkippedModifier { continue }

      for binding in varDecl.bindings {
        guard let ident = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.text else {
          continue
        }
        if ignoredKeys.contains(ident) { continue }

        if binding.accessorBlock != nil {
          if let computedDefault = computedStringArrayDefaults[ident] {
            settings.append(
              SettingDescriptor(name: ident, kind: .stringArray, defaultExpr: computedDefault)
            )
            seenNames.insert(ident)
          }
          continue
        }

        guard let typeAnnotation = binding.typeAnnotation else {
          if emitDiagnostics {
            emitMacroError(
              "Stored setting '\(ident)' must declare an explicit type annotation (or be listed in ignoredKeys).",
              id: "schema-missing-type",
              at: binding,
              in: context
            )
          }
          return nil
        }

        guard let initializer = binding.initializer else {
          if emitDiagnostics {
            emitMacroError(
              "Stored setting '\(ident)' must declare a default value initializer (or be listed in ignoredKeys).",
              id: "schema-missing-default",
              at: binding,
              in: context
            )
          }
          return nil
        }

        let normalizedType = typeAnnotation.type.trimmedDescription.filter { !$0.isWhitespace }
        guard let kind = parseSettingKind(normalizedType) else {
          if emitDiagnostics {
            emitMacroError(
              "Unsupported setting type '\(typeAnnotation.type.trimmedDescription)' for '\(ident)'. Supported types: String, Bool, Double, Int, [String]. Add custom properties to ignoredKeys.",
              id: "schema-unsupported-type",
              at: typeAnnotation.type,
              in: context
            )
          }
          return nil
        }

        settings.append(
          SettingDescriptor(
            name: ident,
            kind: kind,
            defaultExpr: initializer.value.trimmedDescription
          )
        )
        seenNames.insert(ident)
      }
    }

    for key in appearanceKeysList where !seenNames.contains(key) {
      if emitDiagnostics {
        emitMacroError(
          "Appearance key '\(key)' does not match any setting property on \(typeName).",
          id: "schema-unknown-appearance-key",
          at: attribute,
          in: context
        )
      }
      return nil
    }

    for key in unscopedMigrationKeysList where !seenNames.contains(key) {
      if emitDiagnostics {
        emitMacroError(
          "Unscoped migration key '\(key)' does not match any setting property on \(typeName).",
          id: "schema-unknown-unscoped-key",
          at: attribute,
          in: context
        )
      }
      return nil
    }

    for key in computedStringArrayDefaults.keys.sorted() where !seenNames.contains(key) {
      if emitDiagnostics {
        emitMacroError(
          "Computed string-array key '\(key)' does not match any computed var on \(typeName).",
          id: "schema-unknown-computed-key",
          at: attribute,
          in: context
        )
      }
      return nil
    }

    return ParsedConfig(
      typeName: typeName,
      accessPrefix: accessPrefix,
      settings: settings,
      appearanceKeys: Set(appearanceKeysList),
      unscopedMigrationKeys: Set(unscopedMigrationKeysList),
      hasCustomHooks: hasCustomHooks
    )
  }

  private static func parseSettingKind(_ normalizedType: String) -> SettingKind? {
    switch normalizedType {
    case "String": return .string
    case "Bool": return .bool
    case "Double": return .double
    case "Int": return .int
    case "[String]", "Array<String>": return .stringArray
    default: return nil
    }
  }

  private static func parseStringLiteral(_ expr: ExprSyntax) -> String? {
    guard let stringLit = expr.as(StringLiteralExprSyntax.self),
          stringLit.segments.count <= 1
    else {
      return nil
    }
    if stringLit.segments.isEmpty { return "" }
    guard let segment = stringLit.segments.first?.as(StringSegmentSyntax.self) else {
      return nil
    }
    return segment.content.text
  }

  private static func parseStringArray(_ expr: ExprSyntax) -> [String]? {
    guard let arrayExpr = expr.as(ArrayExprSyntax.self) else { return nil }
    var values: [String] = []
    for element in arrayExpr.elements {
      guard let value = parseStringLiteral(element.expression) else { return nil }
      values.append(value)
    }
    return values
  }

  private static func parseStringToExprDictionary(_ expr: ExprSyntax) -> [String: String]? {
    guard let dictExpr = expr.as(DictionaryExprSyntax.self) else { return nil }
    switch dictExpr.content {
    case .colon:
      return [:]
    case .elements(let elements):
      var result: [String: String] = [:]
      for element in elements {
        guard let key = parseStringLiteral(element.key) else { return nil }
        result[key] = element.value.trimmedDescription
      }
      return result
    }
  }

  private static func indent(_ text: String, spaces: Int) -> String {
    guard !text.isEmpty else { return "" }
    let pad = String(repeating: " ", count: spaces)
    return text
      .split(separator: "\n", omittingEmptySubsequences: false)
      .map { $0.isEmpty ? "" : pad + $0 }
      .joined(separator: "\n")
  }
}
