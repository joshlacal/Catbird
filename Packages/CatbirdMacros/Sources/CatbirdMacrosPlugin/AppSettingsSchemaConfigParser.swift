import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxMacros

extension AppSettingsSchemaMacro {
  private struct DiagnosticSink<Context: MacroExpansionContext> {
    let emitDiagnostics: Bool
    let context: Context

    func error(_ message: String, id: String, at node: some SyntaxProtocol) {
      if emitDiagnostics {
        emitMacroError(message, id: id, at: node, in: context)
      }
    }
  }

  struct ParsedArguments {
    var appearanceKeys: [String] = []
    var unscopedMigrationKeys: [String] = []
    var ignoredKeys: Set<String> = []
    var computedStringArrayDefaults: [String: String] = [:]
    var hasCustomHooks = false
  }

  static func parseConfig(
    attribute: AttributeSyntax,
    declaration: some DeclGroupSyntax,
    emitDiagnostics: Bool,
    in context: some MacroExpansionContext
  ) -> ParsedConfig? {
    let sink = DiagnosticSink(emitDiagnostics: emitDiagnostics, context: context)
    let typeHeader = extractTypeHeader(
      from: declaration,
      attribute: attribute,
      sink: sink
    )
    guard let (typeName, modifiers) = typeHeader else {
      return nil
    }

    let isPublic = modifiers.contains { $0.name.tokenKind == .keyword(.public) }
    let accessPrefix = isPublic ? "public " : ""

    guard let parsedArgs = parseAttributeArguments(from: attribute, sink: sink),
      let (settings, seenNames) = parseSettings(from: declaration, args: parsedArgs, sink: sink),
      validateKeys(
        args: parsedArgs,
        seenNames: seenNames,
        typeName: typeName,
        attribute: attribute,
        sink: sink
      )
    else {
      return nil
    }

    return ParsedConfig(
      typeName: typeName,
      accessPrefix: accessPrefix,
      settings: settings,
      appearanceKeys: Set(parsedArgs.appearanceKeys),
      unscopedMigrationKeys: Set(parsedArgs.unscopedMigrationKeys),
      hasCustomHooks: parsedArgs.hasCustomHooks
    )
  }

  private static func extractTypeHeader<C: MacroExpansionContext>(
    from declaration: some DeclGroupSyntax,
    attribute: AttributeSyntax,
    sink: DiagnosticSink<C>
  ) -> (String, DeclModifierListSyntax)? {
    if let classDecl = declaration.as(ClassDeclSyntax.self) {
      return (classDecl.name.text, classDecl.modifiers)
    }
    if let structDecl = declaration.as(StructDeclSyntax.self) {
      return (structDecl.name.text, structDecl.modifiers)
    }
    sink.error(
      "@AppSettingsSchema can only be applied to a class or struct.",
      id: "schema-invalid-target",
      at: attribute
    )
    return nil
  }

  private static func parseAttributeArguments<C: MacroExpansionContext>(
    from attribute: AttributeSyntax,
    sink: DiagnosticSink<C>
  ) -> ParsedArguments? {
    var result = ParsedArguments()
    guard let arguments = attribute.arguments?.as(LabeledExprListSyntax.self) else {
      return result
    }

    for arg in arguments where !applyAttributeArgument(arg, to: &result, sink: sink) {
      return nil
    }
    return result
  }

  private static func applyAttributeArgument<C: MacroExpansionContext>(
    _ arg: LabeledExprSyntax,
    to result: inout ParsedArguments,
    sink: DiagnosticSink<C>
  ) -> Bool {
    guard let label = arg.label?.text else {
      return true
    }
    switch label {
    case "appearanceKeys", "unscopedMigrationKeys", "ignoredKeys":
      return applyStringArrayArgument(label: label, expression: arg.expression, to: &result, sink: sink)
    case "computedStringArrayDefaults":
      return applyComputedDefaultsArgument(arg.expression, to: &result, sink: sink)
    case "hasCustomHooks":
      return applyHasCustomHooksArgument(arg.expression, to: &result, sink: sink)
    default:
      return true
    }
  }

  private static func applyStringArrayArgument<C: MacroExpansionContext>(
    label: String,
    expression: ExprSyntax,
    to result: inout ParsedArguments,
    sink: DiagnosticSink<C>
  ) -> Bool {
    let errorID: String
    switch label {
    case "appearanceKeys":
      errorID = "schema-invalid-appearance-keys"
    case "unscopedMigrationKeys":
      errorID = "schema-invalid-unscoped-keys"
    default:
      errorID = "schema-invalid-ignored-keys"
    }
    let values = parseRequiredStringArray(
      expression,
      message: "'\(label)' must be an array of string literals.",
      id: errorID,
      sink: sink
    )
    guard let values else {
      return false
    }
    switch label {
    case "appearanceKeys":
      result.appearanceKeys = values
    case "unscopedMigrationKeys":
      result.unscopedMigrationKeys = values
    default:
      result.ignoredKeys = Set(values)
    }
    return true
  }

  private static func applyComputedDefaultsArgument<C: MacroExpansionContext>(
    _ expression: ExprSyntax,
    to result: inout ParsedArguments,
    sink: DiagnosticSink<C>
  ) -> Bool {
    guard let dict = parseStringToExprDictionary(expression) else {
      sink.error(
        "'computedStringArrayDefaults' must be a dictionary literal mapping string keys to array expressions.",
        id: "schema-invalid-computed-defaults",
        at: expression
      )
      return false
    }
    result.computedStringArrayDefaults = dict
    return true
  }

  private static func applyHasCustomHooksArgument<C: MacroExpansionContext>(
    _ expression: ExprSyntax,
    to result: inout ParsedArguments,
    sink: DiagnosticSink<C>
  ) -> Bool {
    guard let boolLit = expression.as(BooleanLiteralExprSyntax.self) else {
      sink.error(
        "'hasCustomHooks' must be a boolean literal.",
        id: "schema-invalid-custom-hooks",
        at: expression
      )
      return false
    }
    result.hasCustomHooks = boolLit.literal.tokenKind == .keyword(.true)
    return true
  }

  private static func parseRequiredStringArray<C: MacroExpansionContext>(
    _ expr: ExprSyntax,
    message: String,
    id: String,
    sink: DiagnosticSink<C>
  ) -> [String]? {
    guard let values = parseStringArray(expr) else {
      sink.error(message, id: id, at: expr)
      return nil
    }
    return values
  }

  private static func parseSettings<C: MacroExpansionContext>(
    from declaration: some DeclGroupSyntax,
    args: ParsedArguments,
    sink: DiagnosticSink<C>
  ) -> ([SettingDescriptor], Set<String>)? {
    var settings: [SettingDescriptor] = []
    var seenNames: Set<String> = []

    for member in declaration.memberBlock.members {
      guard let varDecl = member.decl.as(VariableDeclSyntax.self),
        varDecl.bindingSpecifier.tokenKind == .keyword(.var),
        !hasSkippedModifier(varDecl)
      else {
        continue
      }

      for binding in varDecl.bindings {
        guard let descriptor = parseBinding(binding, args: args, sink: sink) else {
          return nil
        }
        if let setting = descriptor {
          settings.append(setting)
          seenNames.insert(setting.name)
        }
      }
    }
    return (settings, seenNames)
  }

  private static func hasSkippedModifier(_ varDecl: VariableDeclSyntax) -> Bool {
    varDecl.modifiers.contains { modifier in
      switch modifier.name.tokenKind {
      case .keyword(.static), .keyword(.class), .keyword(.private), .keyword(.fileprivate):
        return true
      default:
        return false
      }
    }
  }

  private static func parseBinding<C: MacroExpansionContext>(
    _ binding: PatternBindingSyntax,
    args: ParsedArguments,
    sink: DiagnosticSink<C>
  ) -> SettingDescriptor?? {
    guard let ident = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.text,
      !args.ignoredKeys.contains(ident)
    else {
      return .some(nil)
    }

    if binding.accessorBlock != nil {
      guard let computedDefault = args.computedStringArrayDefaults[ident] else {
        return .some(nil)
      }
      return .some(SettingDescriptor(name: ident, kind: .stringArray, defaultExpr: computedDefault))
    }

    guard let typeAnnotation = binding.typeAnnotation else {
      sink.error(
        "Stored setting '\(ident)' must declare an explicit type annotation (or be listed in ignoredKeys).",
        id: "schema-missing-type",
        at: binding
      )
      return nil
    }

    guard let initializer = binding.initializer else {
      sink.error(
        "Stored setting '\(ident)' must declare a default value initializer (or be listed in ignoredKeys).",
        id: "schema-missing-default",
        at: binding
      )
      return nil
    }

    let normalizedType = typeAnnotation.type.trimmedDescription.filter { !$0.isWhitespace }
    guard let kind = parseSettingKind(normalizedType) else {
      let typeDesc = typeAnnotation.type.trimmedDescription
      sink.error(
        "Unsupported setting type '\(typeDesc)' for '\(ident)'. Supported types: String, Bool, Double, Int, [String]. Add custom properties to ignoredKeys.",
        id: "schema-unsupported-type",
        at: typeAnnotation.type
      )
      return nil
    }

    return .some(
      SettingDescriptor(
        name: ident,
        kind: kind,
        defaultExpr: initializer.value.trimmedDescription
      )
    )
  }

  private static func validateKeys<C: MacroExpansionContext>(
    args: ParsedArguments,
    seenNames: Set<String>,
    typeName: String,
    attribute: AttributeSyntax,
    sink: DiagnosticSink<C>
  ) -> Bool {
    for key in args.appearanceKeys where !seenNames.contains(key) {
      sink.error(
        "Appearance key '\(key)' does not match any setting property on \(typeName).",
        id: "schema-unknown-appearance-key",
        at: attribute
      )
      return false
    }

    for key in args.unscopedMigrationKeys where !seenNames.contains(key) {
      sink.error(
        "Unscoped migration key '\(key)' does not match any setting property on \(typeName).",
        id: "schema-unknown-unscoped-key",
        at: attribute
      )
      return false
    }

    for key in args.computedStringArrayDefaults.keys.sorted() where !seenNames.contains(key) {
      sink.error(
        "Computed string-array key '\(key)' does not match any computed var on \(typeName).",
        id: "schema-unknown-computed-key",
        at: attribute
      )
      return false
    }

    return true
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
}
