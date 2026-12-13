import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

public struct CachedJSONMacro: PeerMacro {
  private struct ParsedType {
    let wrappedType: String
    let isOptional: Bool
  }

  private struct ParsedArguments {
    let parsedType: ParsedType
    var explicitName: String?
    var defaultExpr: String?
    var emptyJSONLiteral: String?
    var coderBackend = "petrel"
  }

  public static func expansion(
    of node: AttributeSyntax,
    providingPeersOf declaration: some DeclSyntaxProtocol,
    in context: some MacroExpansionContext
  ) throws -> [DeclSyntax] {
    guard let (binding, storageName) = extractStorageBinding(from: declaration, in: context),
      let args = parseArguments(from: node, in: context),
      let computedName = resolveComputedName(
        explicitName: args.explicitName,
        storageName: storageName,
        at: binding,
        in: context
      )
    else {
      return []
    }

    if !args.parsedType.isOptional && args.defaultExpr == nil {
      emitMacroError(
        "Non-optional @CachedJSON property '\(computedName)' requires a 'default:' fallback expression.",
        id: "cached-json-missing-default",
        at: node,
        in: context
      )
      return []
    }

    let wrappedType = args.parsedType.wrappedType
    let propertyType = args.parsedType.isOptional ? "\(wrappedType)?" : wrappedType
    let cacheName = "__\(computedName)Cache"
    let cacheDecl: DeclSyntax =
      "static let \(raw: cacheName) = CachedJSONDecodeCache<\(raw: propertyType)>()"

    let computedDecl = makeComputedPropertyDecl(
      computedName: computedName,
      storageName: storageName,
      cacheName: cacheName,
      propertyType: propertyType,
      args: args
    )

    return [cacheDecl, computedDecl]
  }
}

extension CachedJSONMacro {
  private static func extractStorageBinding(
    from declaration: some DeclSyntaxProtocol,
    in context: some MacroExpansionContext
  ) -> (PatternBindingSyntax, String)? {
    guard let varDecl = declaration.as(VariableDeclSyntax.self),
      varDecl.bindingSpecifier.tokenKind == .keyword(.var)
    else {
      emitMacroError(
        "@CachedJSON can only be applied to a stored 'var' String property.",
        id: "cached-json-not-var",
        at: declaration,
        in: context
      )
      return nil
    }

    guard varDecl.bindings.count == 1,
      let binding = varDecl.bindings.first,
      let storageName = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.text
    else {
      emitMacroError(
        "@CachedJSON requires a single named property binding.",
        id: "cached-json-single-binding",
        at: declaration,
        in: context
      )
      return nil
    }

    if binding.accessorBlock != nil {
      emitMacroError(
        "@CachedJSON must be attached to the stored JSON String property, not a computed property.",
        id: "cached-json-not-stored",
        at: declaration,
        in: context
      )
      return nil
    }

    return (binding, storageName)
  }

  private static func parseArguments(
    from node: AttributeSyntax,
    in context: some MacroExpansionContext
  ) -> ParsedArguments? {
    guard let arguments = node.arguments?.as(LabeledExprListSyntax.self),
      let typeArg = arguments.first,
      typeArg.label == nil
    else {
      emitMacroError(
        "@CachedJSON requires a decoded type argument, e.g. @CachedJSON([String].self, default: []).",
        id: "cached-json-missing-type",
        at: node,
        in: context
      )
      return nil
    }

    guard let parsedType = parseMetatypeArgument(typeArg.expression) else {
      emitMacroError(
        "First argument to @CachedJSON must be a metatype literal such as '[String].self' or 'FeedViewPreference?.self'.",
        id: "cached-json-invalid-type",
        at: typeArg.expression,
        in: context
      )
      return nil
    }

    var result = ParsedArguments(parsedType: parsedType)
    for arg in arguments.dropFirst() where !applyOptionalArgument(arg, to: &result, in: context) {
      return nil
    }
    return result
  }

  private static func applyOptionalArgument(
    _ arg: LabeledExprSyntax,
    to result: inout ParsedArguments,
    in context: some MacroExpansionContext
  ) -> Bool {
    switch arg.label?.text {
    case "as":
      if arg.expression.is(NilLiteralExprSyntax.self) {
        result.explicitName = nil
      } else if let str = parseStaticString(arg.expression), !str.isEmpty {
        result.explicitName = str
      } else {
        emitMacroError(
          "'as:' must be a non-empty static string literal.",
          id: "cached-json-invalid-name",
          at: arg.expression,
          in: context
        )
        return false
      }

    case "default":
      result.defaultExpr = arg.expression.trimmedDescription

    case "emptyJSON":
      guard arg.expression.is(StringLiteralExprSyntax.self) else {
        emitMacroError(
          "'emptyJSON:' must be a static string literal.",
          id: "cached-json-invalid-empty-json",
          at: arg.expression,
          in: context
        )
        return false
      }
      result.emptyJSONLiteral = arg.expression.trimmedDescription

    case "coder":
      guard let member = arg.expression.as(MemberAccessExprSyntax.self),
        member.declName.baseName.text == "petrel" || member.declName.baseName.text == "foundation"
      else {
        emitMacroError(
          "'coder:' must be '.petrel' or '.foundation'.",
          id: "cached-json-invalid-coder",
          at: arg.expression,
          in: context
        )
        return false
      }
      result.coderBackend = member.declName.baseName.text

    default:
      break
    }

    return true
  }

  private static func resolveComputedName(
    explicitName: String?,
    storageName: String,
    at binding: PatternBindingSyntax,
    in context: some MacroExpansionContext
  ) -> String? {
    if let explicitName {
      return explicitName
    }
    if storageName.hasSuffix("Data"), storageName.count > 4 {
      return String(storageName.dropLast(4))
    }
    emitMacroError(
      "Cannot derive computed property name from '\(storageName)'. Suffix the stored property with 'Data' or pass 'as: \"...\"'.",
      id: "cached-json-cannot-derive-name",
      at: binding,
      in: context
    )
    return nil
  }

  private struct ComputedPropertySpec {
    let computedName: String
    let storageName: String
    let cacheName: String
    let propertyType: String
    let wrappedType: String
    let coderType: String
    let emptyJSON: String
    let fallback: String
  }

  private static func makeComputedPropertyDecl(
    computedName: String,
    storageName: String,
    cacheName: String,
    propertyType: String,
    args: ParsedArguments
  ) -> DeclSyntax {
    let spec = ComputedPropertySpec(
      computedName: computedName,
      storageName: storageName,
      cacheName: cacheName,
      propertyType: propertyType,
      wrappedType: args.parsedType.wrappedType,
      coderType: args.coderBackend == "petrel" ? "JSONCoders" : "CachedJSONFoundationCoders",
      emptyJSON: args.emptyJSONLiteral ?? (args.parsedType.isOptional ? "\"{}\"" : "\"[]\""),
      fallback: args.defaultExpr ?? ""
    )

    if args.parsedType.isOptional {
      return makeOptionalComputedPropertyDecl(spec: spec)
    }
    return makeNonOptionalComputedPropertyDecl(spec: spec)
  }

  private static func makeOptionalComputedPropertyDecl(spec: ComputedPropertySpec) -> DeclSyntax {
    """
    var \(raw: spec.computedName): \(raw: spec.propertyType) {
        get {
            let raw = \(raw: spec.storageName)
            guard !raw.isEmpty, raw != \(raw: spec.emptyJSON) else {
                return nil
            }
            return Self.\(raw: spec.cacheName).value(for: raw) { raw in
                try? \(raw: spec.coderType).decode(\(raw: spec.wrappedType).self, from: Data(raw.utf8))
            }
        }
        set {
            if let value = newValue,
               let data = try? \(raw: spec.coderType).encode(value),
               let encoded = String(data: data, encoding: .utf8)
            {
                \(raw: spec.storageName) = encoded
                Self.\(raw: spec.cacheName).store(value, for: encoded)
            } else {
                \(raw: spec.storageName) = \(raw: spec.emptyJSON)
            }
        }
    }
    """
  }

  private static func makeNonOptionalComputedPropertyDecl(spec: ComputedPropertySpec) -> DeclSyntax {
    """
    var \(raw: spec.computedName): \(raw: spec.propertyType) {
        get {
            Self.\(raw: spec.cacheName).value(for: \(raw: spec.storageName)) { raw in
                (try? \(raw: spec.coderType).decode(\(raw: spec.wrappedType).self, from: Data(raw.utf8))) ?? \(raw: spec.fallback)
            }
        }
        set {
            if let data = try? \(raw: spec.coderType).encode(newValue) {
                if let encoded = String(data: data, encoding: .utf8) {
                    \(raw: spec.storageName) = encoded
                    Self.\(raw: spec.cacheName).store(newValue, for: encoded)
                } else {
                    \(raw: spec.storageName) = \(raw: spec.emptyJSON)
                }
            }
        }
    }
    """
  }

  private static func parseMetatypeArgument(_ expr: ExprSyntax) -> ParsedType? {
    guard let memberAccess = expr.as(MemberAccessExprSyntax.self),
      memberAccess.declName.baseName.text == "self",
      let base = memberAccess.base
    else {
      return nil
    }

    var rawType = base.trimmedDescription
    while rawType.hasPrefix("("), rawType.hasSuffix(")") {
      let inner = trimWhitespace(rawType.dropFirst().dropLast())
      if inner.isEmpty { break }
      rawType = inner
    }

    if rawType.hasSuffix("?") {
      let wrapped = trimWhitespace(rawType.dropLast())
      guard !wrapped.isEmpty else { return nil }
      return ParsedType(wrappedType: wrapped, isOptional: true)
    }

    if rawType.hasPrefix("Optional<"), rawType.hasSuffix(">") {
      let wrapped = trimWhitespace(rawType.dropFirst("Optional<".count).dropLast())
      guard !wrapped.isEmpty else { return nil }
      return ParsedType(wrappedType: wrapped, isOptional: true)
    }

    return ParsedType(wrappedType: rawType, isOptional: false)
  }

  private static func trimWhitespace(_ substring: Substring) -> String {
    var slice = substring
    while let first = slice.first, first.isWhitespace {
      slice = slice.dropFirst()
    }
    while let last = slice.last, last.isWhitespace {
      slice = slice.dropLast()
    }
    return String(slice)
  }

  private static func parseStaticString(_ expr: ExprSyntax) -> String? {
    guard let stringLit = expr.as(StringLiteralExprSyntax.self),
      stringLit.segments.count == 1,
      let segment = stringLit.segments.first?.as(StringSegmentSyntax.self)
    else {
      return nil
    }
    return segment.content.text
  }
}
