import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

public struct TrackedSettingMacro: AccessorMacro {
  private enum FallbackKind: String {
    case modelDefault
    case theme
    case accentColor
    case font
    case webView
  }

  private struct ParsedArguments {
    var fallback: FallbackKind = .modelDefault
    var alwaysSave = false
  }

  public static func expansion(
    of node: AttributeSyntax,
    providingAccessorsOf declaration: some DeclSyntaxProtocol,
    in context: some MacroExpansionContext
  ) throws -> [AccessorDeclSyntax] {
    guard let propertyName = extractPropertyName(from: declaration, in: context),
      let args = parseArguments(from: node, in: context)
    else {
      return []
    }

    let (getDefaultExpr, setDefaultExpr) = defaultExpressions(
      for: propertyName,
      fallback: args.fallback
    )

    let getter: AccessorDeclSyntax = """
      get {
          getSetting(\\.\(raw: propertyName), \\.\(raw: propertyName), default: \(raw: getDefaultExpr))
      }
      """

    let setter: AccessorDeclSyntax
    if args.alwaysSave {
      setter = """
        set {
            setSetting(\\.\(raw: propertyName), \\.\(raw: propertyName), newValue, default: \(raw: setDefaultExpr), alwaysSave: true)
        }
        """
    } else {
      setter = """
        set {
            setSetting(\\.\(raw: propertyName), \\.\(raw: propertyName), newValue, default: \(raw: setDefaultExpr))
        }
        """
    }

    return [getter, setter]
  }

  private static func extractPropertyName(
    from declaration: some DeclSyntaxProtocol,
    in context: some MacroExpansionContext
  ) -> String? {
    guard let varDecl = declaration.as(VariableDeclSyntax.self),
      varDecl.bindingSpecifier.tokenKind == .keyword(.var)
    else {
      emitMacroError(
        "@TrackedSetting can only be applied to a 'var' property.",
        id: "tracked-setting-not-var",
        at: declaration,
        in: context
      )
      return nil
    }

    guard varDecl.bindings.count == 1,
      let binding = varDecl.bindings.first,
      let propertyName = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.text
    else {
      emitMacroError(
        "@TrackedSetting requires a single named property binding.",
        id: "tracked-setting-single-binding",
        at: declaration,
        in: context
      )
      return nil
    }

    if binding.accessorBlock != nil {
      emitMacroError(
        "@TrackedSetting cannot be applied to a property that already defines accessors.",
        id: "tracked-setting-existing-accessors",
        at: declaration,
        in: context
      )
      return nil
    }

    return propertyName
  }

  private static func parseArguments(
    from node: AttributeSyntax,
    in context: some MacroExpansionContext
  ) -> ParsedArguments? {
    var result = ParsedArguments()
    guard let arguments = node.arguments?.as(LabeledExprListSyntax.self) else {
      return result
    }

    for arg in arguments {
      switch arg.label?.text {
      case "fallback":
        guard let memberAccess = arg.expression.as(MemberAccessExprSyntax.self),
          let parsed = FallbackKind(rawValue: memberAccess.declName.baseName.text)
        else {
          emitMacroError(
            "Unsupported fallback value '\(arg.expression.trimmedDescription)'. Expected .modelDefault, .theme, .accentColor, .font, or .webView.",
            id: "tracked-setting-invalid-fallback",
            at: arg.expression,
            in: context
          )
          return nil
        }
        result.fallback = parsed

      case "alwaysSave":
        guard let boolLit = arg.expression.as(BooleanLiteralExprSyntax.self) else {
          emitMacroError(
            "'alwaysSave' must be a boolean literal.",
            id: "tracked-setting-invalid-always-save",
            at: arg.expression,
            in: context
          )
          return nil
        }
        result.alwaysSave = boolLit.literal.tokenKind == .keyword(.true)

      default:
        break
      }
    }

    return result
  }

  private static func defaultExpressions(
    for propertyName: String,
    fallback: FallbackKind
  ) -> (String, String) {
    switch fallback {
    case .modelDefault:
      return ("defaults.\(propertyName)", "defaults.\(propertyName)")
    case .theme:
      let expr = "loadThemeSettingsFromUserDefaults().\(propertyName)"
      return (expr, expr)
    case .accentColor:
      return ("loadAccentColorFromUserDefaults()", "defaults.\(propertyName)")
    case .font:
      let expr = "loadFontSettingsFromUserDefaults().\(propertyName)"
      return (expr, expr)
    case .webView:
      let expr = "loadWebViewSettingsFromUserDefaults().\(propertyName)"
      return (expr, expr)
    }
  }
}

public struct AppSettingsSyncMacro: MemberMacro {
  private struct ParsedSyncArguments {
    let modelType: String
    let untrackedSyncKeys: [String]
  }

  public static func expansion(
    of node: AttributeSyntax,
    providingMembersOf declaration: some DeclGroupSyntax,
    conformingTo protocols: [TypeSyntax],
    in context: some MacroExpansionContext
  ) throws -> [DeclSyntax] {
    guard let targetTypeName = extractTargetTypeName(from: declaration, at: node, in: context),
      let args = parseArguments(from: node, in: context)
    else {
      return []
    }

    let trackedNames = collectTrackedNames(from: declaration)
    return [
      buildUpdateMethod(
        targetTypeName: targetTypeName,
        modelType: args.modelType,
        trackedNames: trackedNames,
        untrackedSyncKeys: args.untrackedSyncKeys
      )
    ]
  }

  private static func extractTargetTypeName(
    from declaration: some DeclGroupSyntax,
    at node: AttributeSyntax,
    in context: some MacroExpansionContext
  ) -> String? {
    if let extensionDecl = declaration.as(ExtensionDeclSyntax.self) {
      return extensionDecl.extendedType.trimmedDescription
    }
    if let classDecl = declaration.as(ClassDeclSyntax.self) {
      return classDecl.name.text
    }
    emitMacroError(
      "@AppSettingsSync can only be applied to a class or extension.",
      id: "sync-invalid-target",
      at: node,
      in: context
    )
    return nil
  }

  private static func parseArguments(
    from node: AttributeSyntax,
    in context: some MacroExpansionContext
  ) -> ParsedSyncArguments? {
    var modelTypeName: String?
    var untrackedSyncKeys: [String] = []

    if let arguments = node.arguments?.as(LabeledExprListSyntax.self) {
      for arg in arguments {
        switch arg.label?.text {
        case "modelType":
          guard let parsed = parseModelType(arg.expression, in: context) else { return nil }
          modelTypeName = parsed
        case "untrackedSyncKeys":
          guard let keys = parseUntrackedSyncKeys(arg.expression, in: context) else { return nil }
          untrackedSyncKeys = keys
        default:
          break
        }
      }
    }

    guard let modelType = modelTypeName else {
      emitMacroError(
        "@AppSettingsSync requires a 'modelType:' argument.",
        id: "sync-missing-model-type",
        at: node,
        in: context
      )
      return nil
    }

    return ParsedSyncArguments(modelType: modelType, untrackedSyncKeys: untrackedSyncKeys)
  }

  private static func parseModelType(
    _ expr: ExprSyntax,
    in context: some MacroExpansionContext
  ) -> String? {
    guard let memberAccess = expr.as(MemberAccessExprSyntax.self),
      memberAccess.declName.baseName.text == "self",
      let base = memberAccess.base
    else {
      emitMacroError(
        "'modelType' must be a metatype literal such as 'AppSettingsModel.self'.",
        id: "sync-invalid-model-type",
        at: expr,
        in: context
      )
      return nil
    }
    return base.trimmedDescription
  }

  private static func parseUntrackedSyncKeys(
    _ expr: ExprSyntax,
    in context: some MacroExpansionContext
  ) -> [String]? {
    guard let arrayExpr = expr.as(ArrayExprSyntax.self) else {
      emitMacroError(
        "'untrackedSyncKeys' must be an array of string literals.",
        id: "sync-invalid-untracked-keys",
        at: expr,
        in: context
      )
      return nil
    }

    var keys: [String] = []
    for element in arrayExpr.elements {
      guard let stringLit = element.expression.as(StringLiteralExprSyntax.self),
        stringLit.segments.count == 1,
        let seg = stringLit.segments.first?.as(StringSegmentSyntax.self)
      else {
        emitMacroError(
          "'untrackedSyncKeys' elements must be static string literals.",
          id: "sync-invalid-untracked-key-element",
          at: element.expression,
          in: context
        )
        return nil
      }
      keys.append(seg.content.text)
    }
    return keys
  }

  private static func collectTrackedNames(from declaration: some DeclGroupSyntax) -> [String] {
    var trackedNames: [String] = []
    for member in declaration.memberBlock.members {
      guard let varDecl = member.decl.as(VariableDeclSyntax.self) else { continue }
      let hasTrackedAttribute = varDecl.attributes.contains { attrElement in
        guard case .attribute(let attr) = attrElement else { return false }
        let name = attr.attributeName.trimmedDescription
        return name == "TrackedSetting" || name.hasSuffix(".TrackedSetting")
      }
      guard hasTrackedAttribute else { continue }
      for binding in varDecl.bindings {
        if let name = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.text {
          trackedNames.append(name)
        }
      }
    }
    return trackedNames
  }

  private static func buildUpdateMethod(
    targetTypeName: String,
    modelType: String,
    trackedNames: [String],
    untrackedSyncKeys: [String]
  ) -> DeclSyntax {
    var bodyLines: [String] = [
      """
      func sync<T: Equatable>(
          _ keyPath: KeyPath<\(targetTypeName), T>,
          _ modelKeyPath: ReferenceWritableKeyPath<\(modelType), T>
      ) {
          if target[keyPath: modelKeyPath] != source[keyPath: modelKeyPath] {
              withMutation(keyPath: keyPath) {
                  target[keyPath: modelKeyPath] = source[keyPath: modelKeyPath]
              }
          }
      }
      """
    ]

    for name in trackedNames {
      bodyLines.append("sync(\\.\(name), \\.\(name))")
    }

    for key in untrackedSyncKeys {
      bodyLines.append(
        """
        if target.\(key) != source.\(key) {
            target.\(key) = source.\(key)
        }
        """
      )
    }

    let joined = bodyLines.joined(separator: "\n")
    let lines = joined.split(separator: "\n", omittingEmptySubsequences: false)
    let indentedBody = lines.map { $0.isEmpty ? "" : "    " + $0 }.joined(separator: "\n")

    return """
      fileprivate func updateModelIfChanged(from source: \(raw: modelType), into target: \(raw: modelType)) {
      \(raw: indentedBody)
      }
      """
  }
}
