import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxBuilder
import SwiftSyntaxMacros

public struct CachedJSONMacro: PeerMacro {
  public static func expansion(
    of node: AttributeSyntax,
    providingPeersOf declaration: some DeclSyntaxProtocol,
    in context: some MacroExpansionContext
  ) throws -> [DeclSyntax] {
    guard let varDecl = declaration.as(VariableDeclSyntax.self),
          varDecl.bindingSpecifier.tokenKind == .keyword(.var)
    else {
      emitMacroError(
        "@CachedJSON can only be applied to a stored 'var' String property.",
        id: "cached-json-not-var",
        at: declaration,
        in: context
      )
      return []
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
      return []
    }

    if binding.accessorBlock != nil {
      emitMacroError(
        "@CachedJSON must be attached to the stored JSON String property, not a computed property.",
        id: "cached-json-not-stored",
        at: declaration,
        in: context
      )
      return []
    }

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
      return []
    }

    guard let parsedType = parseMetatypeArgument(typeArg.expression) else {
      emitMacroError(
        "First argument to @CachedJSON must be a metatype literal such as '[String].self' or 'FeedViewPreference?.self'.",
        id: "cached-json-invalid-type",
        at: typeArg.expression,
        in: context
      )
      return []
    }

    var explicitName: String?
    var defaultExpr: String?
    var emptyJSONLiteral: String?
    var coderBackend = "petrel"

    for arg in arguments.dropFirst() {
      switch arg.label?.text {
      case "as":
        if arg.expression.is(NilLiteralExprSyntax.self) {
          explicitName = nil
        } else if let str = parseStaticString(arg.expression), !str.isEmpty {
          explicitName = str
        } else {
          emitMacroError(
            "'as:' must be a non-empty static string literal.",
            id: "cached-json-invalid-name",
            at: arg.expression,
            in: context
          )
          return []
        }

      case "default":
        defaultExpr = arg.expression.trimmedDescription

      case "emptyJSON":
        guard arg.expression.is(StringLiteralExprSyntax.self) else {
          emitMacroError(
            "'emptyJSON:' must be a static string literal.",
            id: "cached-json-invalid-empty-json",
            at: arg.expression,
            in: context
          )
          return []
        }
        emptyJSONLiteral = arg.expression.trimmedDescription

      case "coder":
        guard let member = arg.expression.as(MemberAccessExprSyntax.self) else {
          emitMacroError(
            "'coder:' must be '.petrel' or '.foundation'.",
            id: "cached-json-invalid-coder",
            at: arg.expression,
            in: context
          )
          return []
        }
        let name = member.declName.baseName.text
        guard name == "petrel" || name == "foundation" else {
          emitMacroError(
            "'coder:' must be '.petrel' or '.foundation'.",
            id: "cached-json-invalid-coder",
            at: arg.expression,
            in: context
          )
          return []
        }
        coderBackend = name

      default:
        break
      }
    }

    let computedName: String
    if let explicitName {
      computedName = explicitName
    } else if storageName.hasSuffix("Data"), storageName.count > 4 {
      computedName = String(storageName.dropLast(4))
    } else {
      emitMacroError(
        "Cannot derive computed property name from '\(storageName)'. Suffix the stored property with 'Data' or pass 'as: \"...\"'.",
        id: "cached-json-cannot-derive-name",
        at: binding,
        in: context
      )
      return []
    }

    if !parsedType.isOptional && defaultExpr == nil {
      emitMacroError(
        "Non-optional @CachedJSON property '\(computedName)' requires a 'default:' fallback expression.",
        id: "cached-json-missing-default",
        at: node,
        in: context
      )
      return []
    }

    let coderType = coderBackend == "petrel" ? "JSONCoders" : "CachedJSONFoundationCoders"
    let cacheName = "__\(computedName)Cache"
    let emptyJSON = emptyJSONLiteral ?? (parsedType.isOptional ? "\"{}\"" : "\"[]\"")
    let propertyType = parsedType.isOptional ? "\(parsedType.wrappedType)?" : parsedType.wrappedType

    let cacheDecl: DeclSyntax =
      "static let \(raw: cacheName) = CachedJSONDecodeCache<\(raw: propertyType)>()"

    let computedDecl: DeclSyntax
    if parsedType.isOptional {
      computedDecl = """
        var \(raw: computedName): \(raw: propertyType) {
            get {
                let raw = \(raw: storageName)
                guard !raw.isEmpty, raw != \(raw: emptyJSON) else {
                    return nil
                }
                return Self.\(raw: cacheName).value(for: raw) { raw in
                    try? \(raw: coderType).decode(\(raw: parsedType.wrappedType).self, from: Data(raw.utf8))
                }
            }
            set {
                if let value = newValue,
                   let data = try? \(raw: coderType).encode(value),
                   let encoded = String(data: data, encoding: .utf8)
                {
                    \(raw: storageName) = encoded
                    Self.\(raw: cacheName).store(value, for: encoded)
                } else {
                    \(raw: storageName) = \(raw: emptyJSON)
                }
            }
        }
        """
    } else {
      let fallback = defaultExpr!
      computedDecl = """
        var \(raw: computedName): \(raw: propertyType) {
            get {
                Self.\(raw: cacheName).value(for: \(raw: storageName)) { raw in
                    (try? \(raw: coderType).decode(\(raw: parsedType.wrappedType).self, from: Data(raw.utf8))) ?? \(raw: fallback)
                }
            }
            set {
                if let data = try? \(raw: coderType).encode(newValue) {
                    if let encoded = String(data: data, encoding: .utf8) {
                        \(raw: storageName) = encoded
                        Self.\(raw: cacheName).store(newValue, for: encoded)
                    } else {
                        \(raw: storageName) = \(raw: emptyJSON)
                    }
                }
            }
        }
        """
    }

    return [cacheDecl, computedDecl]
  }

  private struct ParsedType {
    let wrappedType: String
    let isOptional: Bool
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
