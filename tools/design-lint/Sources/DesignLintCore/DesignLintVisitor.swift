import Foundation
import SwiftSyntax

public struct FileRuleExemptions: Sendable {
    public let exemptRules: Set<LintRuleID>

    public init(exemptRules: Set<LintRuleID> = []) {
        self.exemptRules = exemptRules
    }

    public static func forPath(_ relativePath: String) -> FileRuleExemptions {
        var exempt: Set<LintRuleID> = []
        let normalized = relativePath.replacingOccurrences(of: "\\", with: "/")

        if normalized.hasSuffix("Core/State/FontManager.swift")
            || normalized.hasSuffix("Core/Services/FontManager.swift")
            || normalized.hasSuffix("Core/Extensions/Typography.swift")
            || normalized.hasSuffix("Core/UI/Typography.swift")
            || normalized.hasSuffix("Core/UI/AppUIFont.swift")
            || normalized.hasSuffix("Core/UI/NavigationFontConfig.swift")
        {
            exempt.insert(.rawFont)
        }

        if normalized.hasSuffix("Core/UI/ThemeColors.swift")
            || normalized.hasSuffix("Core/UI/ThemedViewModifiers.swift")
            || normalized.hasSuffix("Core/Extensions/PlatformColors.swift")
        {
            exempt.insert(.rawColor)
        }

        if normalized.hasSuffix("Core/UI/DesignTokens.swift") {
            exempt.insert(.legacyDesignTokens)
            exempt.insert(.rawCornerRadius)
            exempt.insert(.rawColor)
            exempt.insert(.rawFont)
        }

        if normalized.hasSuffix("CatbirdFeedWidget/Shared/WidgetDesignSystem.swift")
            || normalized.hasSuffix("CatbirdNotificationWidget/NotificationWidgetDesignSystem.swift")
        {
            exempt.insert(.rawCornerRadius)
            exempt.insert(.rawFont)
            exempt.insert(.rawColor)
        }

    if normalized.hasSuffix("Core/UI/AdaptiveGlassEffect.swift") {
      exempt.insert(.rawGlassEffect)
    }

    if normalized.hasSuffix("Core/UI/CatbirdUIKitBackdrop.swift") {
      exempt.insert(.legacyMaterial)
    }

        if normalized.contains("Tests/") || normalized.hasSuffix("Tests.swift") {
            exempt.insert(.rawErrorCopy)
            exempt.insert(.unguardedPreviewProvider)
        }

        return FileRuleExemptions(exemptRules: exempt)
    }
}

/// SwiftSyntax AST visitor enforcing Catbird's design-system invariants.
public final class DesignLintVisitor: SyntaxVisitor {
    public private(set) var violations: [Violation] = []

    private let file: String
    private let converter: SourceLocationConverter
    private let ignores: IgnoreDirectiveIndex
    private let exemptions: FileRuleExemptions
    private var nonCatbirdButtonDepth: Int = 0
    private var pushedButtonNodeIDs: Set<SyntaxIdentifier> = []
    private var previewDepth: Int = 0
    private var pushedPreviewNodeIDs: Set<SyntaxIdentifier> = []
    private var approvedDomainErrorTypes: Set<String> = [
        "UserFacingLocalizedError",
        "ChatError",
        "ChatManager.ChatError",
    ]
    private var approvedDomainErrorVarsStack: [Set<String>] = [[]]

    private static let layoutStackTypes: Set<String> = [
        "VStack", "HStack", "LazyVStack", "LazyHStack", "VStackLayout", "HStackLayout", "Grid",
    ]

    private static let rawColorNames: Set<String> = [
        "blue", "white", "black", "gray", "red", "orange", "green",
        "yellow", "purple", "pink", "indigo", "teal", "cyan", "mint", "brown",
    ]

    private static let rawUIColorNames: Set<String> = [
        "systemBlue", "systemRed", "systemGreen", "systemOrange", "systemYellow",
        "systemPink", "systemPurple", "systemTeal", "systemIndigo", "systemMint",
        "systemCyan", "systemBrown", "systemGray", "systemGray2", "systemGray3",
        "systemGray4", "systemGray5", "systemGray6",
        "blue", "red", "green", "orange", "yellow", "purple", "brown",
        "white", "black", "gray", "darkGray", "lightGray", "cyan", "magenta",
    ]

    private static let colorBearingModifiers: Set<String> = [
        "foregroundStyle", "foregroundColor", "tint", "fill", "background",
        "stroke", "strokeBorder", "listRowBackground", "shadow", "accentColor",
    ]

    private static let legacyMaterials: Set<String> = [
        "ultraThinMaterial", "thinMaterial", "regularMaterial",
        "thickMaterial", "ultraThickMaterial",
    ]

    private static let legacyDesignHelpers: Set<String> = [
        "spacingXS", "spacingSM", "spacingMD", "spacingBase", "spacingLG", "spacingXL", "spacingXXL",
        "designFont", "designTitle1", "designTitle2", "designHeadline", "designBody",
        "designBodyLarge", "designCallout", "designCaption", "designFootnote",
        "shadowSubtle", "shadowSoft", "shadowMedium", "shadowStrong",
    ]

    private static let legacyCornerRadiusModifiers: Set<String> = [
        "cornerRadius", "cornerRadiusXS", "cornerRadiusSM", "cornerRadiusMD",
        "cornerRadiusLG", "cornerRadiusXL",
    ]

    private static let uiFontFactories: Set<String> = [
        "systemFont", "boldSystemFont", "italicSystemFont",
        "monospacedSystemFont", "monospacedDigitSystemFont", "preferredFont",
    ]

    private static let interactiveRootTypes: Set<String> = [
        "Button", "Link", "Menu", "ShareLink", "EditButton", "PasteButton",
    ]

    private static let loggingMethodNames: Set<String> = [
        "debug", "info", "notice", "warning", "error", "fault", "critical", "trace", "log",
        "appendLog", "recordError", "recordDiagnostic",
    ]

    private static let loggingFreeFunctions: Set<String> = [
        "os_log", "print", "debugPrint", "NSLog", "dump",
        "assertionFailure", "preconditionFailure", "fatalError",
    ]

    private static let uiErrorSinkTypes: Set<String> = [
        "Text", "Label", "CatbirdNotice", "ToastItem",
        "ErrorStateView", "ContentUnavailableView", "ContentUnavailableStateView",
        "FeedDiscoveryRetryView", "Alert", "Button",
        "errorBanner", "onError",
    ]

    private static let nonUIStringInspectionMethods: Set<String> = [
        "contains", "localizedCaseInsensitiveContains", "hasPrefix", "hasSuffix",
        "lowercased", "uppercased", "range", "isEmpty", "count", "utf8",
    ]

    private static let uiErrorStateExactNames: Set<String> = [
        "error", "message", "failure", "state", "status", "phase",
        "detail", "subtitle", "title", "reason", "issue", "notice",
        "alert", "toast", "banner",
    ]

    private static let uiErrorStateSubstrings: [String] = [
        "error", "message", "issue", "failure", "alert", "banner", "toast", "notice",
        "state", "status", "phase",
    ]

    private static let nonUIVariableSubstrings: [String] = [
        "diagnostic", "debug", "log", "telemetry", "raw",
    ]

    private static let uiLocalVarExactNames: Set<String> = [
        "errorMessage", "alertMessage", "bannerMessage", "toastMessage",
        "failureMessage", "displayMessage", "userMessage", "errorText",
    ]

    public init(
        file: String,
        converter: SourceLocationConverter,
        ignores: IgnoreDirectiveIndex,
        exemptions: FileRuleExemptions
    ) {
        self.file = file
        self.converter = converter
        self.ignores = ignores
        self.exemptions = exemptions
        super.init(viewMode: .sourceAccurate)
        self.violations.append(contentsOf: ignores.unreasonedViolations)
    }

    private func record(_ rule: LintRuleID, at node: some SyntaxProtocol, message: String) {
        guard !exemptions.exemptRules.contains(rule) else { return }
        let loc = converter.location(for: node.positionAfterSkippingLeadingTrivia)
        if ignores.isSuppressed(rule: rule, line: loc.line) {
            return
        }
        violations.append(
            Violation(file: file, line: loc.line, column: loc.column, rule: rule, message: message)
        )
    }

    // MARK: - Function Calls

    public override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
        if calleeIdentifier(node) == "Button", !enclosingChainContainsCatbirdButtonStyle(node) {
            pushedButtonNodeIDs.insert(node.id)
            nonCatbirdButtonDepth += 1
        }
        checkCornerRadiusCall(node)
        checkSpacingAndPaddingCall(node)
        checkFontCall(node)
        checkColorCall(node)
        checkMaterialCall(node)
        checkAnimationCall(node)
        checkLegacyDesignHelpersCall(node)
        checkBespokeButtonChrome(node)
        checkSmallTapTarget(node)
        return .visitChildren
    }

    public override func visitPost(_ node: FunctionCallExprSyntax) {
        if pushedButtonNodeIDs.remove(node.id) != nil {
            nonCatbirdButtonDepth -= 1
        }
    }

    // MARK: - Member Accesses

    public override func visit(_ node: MemberAccessExprSyntax) -> SyntaxVisitorContinueKind {
        let name = node.declName.baseName.text
        let baseText = node.base?.trimmedDescription

        // Legacy DesignTokens.*
        if baseText == "DesignTokens" {
            record(
                .legacyDesignTokens,
                at: node,
                message: "Legacy DesignTokens.\(name) uses the retired 3pt grid; use CatbirdTokens (Space/Radius/ControlHeight/AvatarSize/Motion)."
            )
        }

        // Legacy Material.*
        if Self.legacyMaterials.contains(name) {
            record(
                .legacyMaterial,
                at: node,
                message: "Legacy material .\(name) breaks iOS 26 Liquid Glass and True Black parity; use .catbirdGlass(...) or themed surfaces."
            )
        } else if name == "bar", baseText == "Material" {
            record(
                .legacyMaterial,
                at: node,
                message: "Legacy Material.bar breaks iOS 26 Liquid Glass / True Black parity; use .catbirdGlass(...) or themed surfaces."
            )
        }

        // Raw Color.* and UIColor.*
        if baseText == "Color", Self.rawColorNames.contains(name) {
            record(
                .rawColor,
                at: node,
                message: "Raw Color.\(name) bypasses CatbirdTheme/semantic roles; use CatbirdTheme or Color.accentColor."
            )
        } else if baseText == "UIColor", Self.rawUIColorNames.contains(name) {
            record(
                .rawColor,
                at: node,
                message: "Raw UIColor.\(name) bypasses CatbirdTheme/semantic colors; use ThemeColors or CatbirdTheme."
            )
        }

        // Raw .localizedDescription leaked into UI state or views
        if name == "localizedDescription" {
            checkRawErrorCopy(node)
        }

        return .visitChildren
    }

    // MARK: - Domain Error & Scope Tracking (raw_error_copy)

    public override func visit(_ node: EnumDeclSyntax) -> SyntaxVisitorContinueKind {
        registerIfUserFacingDomainError(name: node.name.text, inheritanceClause: node.inheritanceClause)
        checkPreviewProviderGuard(name: node.name.text, inheritanceClause: node.inheritanceClause, at: node)
        return .visitChildren
    }

    public override func visit(_ node: StructDeclSyntax) -> SyntaxVisitorContinueKind {
        registerIfUserFacingDomainError(name: node.name.text, inheritanceClause: node.inheritanceClause)
        checkPreviewProviderGuard(name: node.name.text, inheritanceClause: node.inheritanceClause, at: node)
        return .visitChildren
    }

    public override func visit(_ node: ClassDeclSyntax) -> SyntaxVisitorContinueKind {
        registerIfUserFacingDomainError(name: node.name.text, inheritanceClause: node.inheritanceClause)
        checkPreviewProviderGuard(name: node.name.text, inheritanceClause: node.inheritanceClause, at: node)
        return .visitChildren
    }

    public override func visit(_ node: ExtensionDeclSyntax) -> SyntaxVisitorContinueKind {
        let extendedName = node.extendedType.trimmedDescription
        registerIfUserFacingDomainError(
            name: extendedName,
            inheritanceClause: node.inheritanceClause
        )
        checkPreviewProviderGuard(name: extendedName, inheritanceClause: node.inheritanceClause, at: node)
        return .visitChildren
    }

    public override func visit(_ node: FunctionDeclSyntax) -> SyntaxVisitorContinueKind {
        var vars: Set<String> = []
        for param in node.signature.parameterClause.parameters {
            let typeName = baseTypeName(from: param.type)
            if approvedDomainErrorTypes.contains(typeName) {
                let localName = (param.secondName ?? param.firstName).text
                if localName != "_" {
                    vars.insert(localName)
                }
            }
        }
        approvedDomainErrorVarsStack.append(vars)
        return .visitChildren
    }

    public override func visitPost(_ node: FunctionDeclSyntax) {
        if approvedDomainErrorVarsStack.count > 1 {
            approvedDomainErrorVarsStack.removeLast()
        }
    }

    public override func visit(_ node: OptionalBindingConditionSyntax) -> SyntaxVisitorContinueKind {
        if let ident = node.pattern.as(IdentifierPatternSyntax.self)?.identifier.text,
           let initExpr = node.initializer?.value
        {
            if isApprovedDomainErrorExpression(initExpr) {
                approvedDomainErrorVarsStack[approvedDomainErrorVarsStack.count - 1].insert(ident)
            }
        }
        return .visitChildren
    }

    public override func visit(_ node: VariableDeclSyntax) -> SyntaxVisitorContinueKind {
        for binding in node.bindings {
            guard let ident = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.text else { continue }
            if let typeAnn = binding.typeAnnotation,
               approvedDomainErrorTypes.contains(baseTypeName(from: typeAnn.type))
            {
                approvedDomainErrorVarsStack[approvedDomainErrorVarsStack.count - 1].insert(ident)
            } else if let initExpr = binding.initializer?.value, isApprovedDomainErrorExpression(initExpr) {
                approvedDomainErrorVarsStack[approvedDomainErrorVarsStack.count - 1].insert(ident)
            }
        }
        return .visitChildren
    }

    public override func visit(_ node: MacroExpansionDeclSyntax) -> SyntaxVisitorContinueKind {
        if node.macroName.text == "Preview" {
            pushedPreviewNodeIDs.insert(node.id)
            previewDepth += 1
        }
        return .visitChildren
    }

    public override func visitPost(_ node: MacroExpansionDeclSyntax) {
        if pushedPreviewNodeIDs.remove(node.id) != nil {
            previewDepth -= 1
        }
    }

    // MARK: - Assignments (UIKit .layer.cornerRadius =)

    public override func visit(_ node: SequenceExprSyntax) -> SyntaxVisitorContinueKind {
        let elements = Array(node.elements)
        guard elements.count >= 3 else { return .visitChildren }
        for i in 0..<(elements.count - 2) {
            guard elements[i + 1].is(AssignmentExprSyntax.self) else { continue }
            let lhs = elements[i]
            let rhsSlice = elements[(i + 2)...]
            if let member = lhs.as(MemberAccessExprSyntax.self),
               member.declName.baseName.text == "cornerRadius",
               isLayerReference(member.base)
            {
                let rhsText = rhsSlice.map(\.trimmedDescription).joined(separator: " ")
                if rhsSlice.count == 1, let only = rhsSlice.first, let val = numericLiteralValue(only), val == 0 {
                    continue
                }
                if rhsText.contains("Radius.") || rhsText.contains("/ 2") || rhsText.contains("/2") || rhsText.contains("* 0.5") {
                    continue
                }
                record(
                    .rawCornerRadius,
                    at: lhs,
                    message: "UIKit .layer.cornerRadius = \(rhsText) must use Radius.<token>.value (with layer.cornerCurve = .continuous)."
                )
            }
        }
        return .visitChildren
    }

    public override func visit(_ node: MacroExpansionExprSyntax) -> SyntaxVisitorContinueKind {
        if node.macroName.text == "Preview" {
            pushedPreviewNodeIDs.insert(node.id)
            previewDepth += 1
        } else if node.macroName.text == "colorLiteral" {
            record(
                .rawColor,
                at: node,
                message: "Raw #colorLiteral(...) hardcodes RGB values; use CatbirdTheme or CatbirdBrand tokens."
            )
        }
        return .visitChildren
    }

    public override func visitPost(_ node: MacroExpansionExprSyntax) {
        if pushedPreviewNodeIDs.remove(node.id) != nil {
            previewDepth -= 1
        }
    }

    // MARK: - Availability Guards (#available / @available)

    public override func visit(_ node: AvailabilityConditionSyntax) -> SyntaxVisitorContinueKind {
        checkAvailabilityArguments(
            node.availabilityArguments,
            at: node,
            keyword: node.availabilityKeyword.text
        )
        return .visitChildren
    }

    public override func visit(_ node: AttributeSyntax) -> SyntaxVisitorContinueKind {
        if node.attributeName.trimmedDescription == "available",
           case .availability(let availabilityArguments) = node.arguments
        {
            checkAvailabilityArguments(
                availabilityArguments,
                at: node,
                keyword: "@available"
            )
        }
        return .visitChildren
    }
    private func isLayerReference(_ expr: ExprSyntax?) -> Bool {
        guard let expr else { return false }
        if let member = expr.as(MemberAccessExprSyntax.self), member.declName.baseName.text == "layer" {
            return true
        }
        if let ref = expr.as(DeclReferenceExprSyntax.self), ref.baseName.text == "layer" {
            return true
        }
        return false
    }

    // MARK: - Rule Checks

    private func checkCornerRadiusCall(_ node: FunctionCallExprSyntax) {
        if let ident = calleeIdentifier(node) {
            if ident == "RoundedRectangle" {
                let args = node.arguments
                if let crArg = argument(named: "cornerRadius", in: args) {
                    let exprText = crArg.expression.trimmedDescription
                    let isRadiusToken = exprText.contains("Radius.") || exprText.hasSuffix(".value")
                    let hasContinuous = argument(named: "style", in: args)?.expression.trimmedDescription.contains(".continuous") == true
                    if !isRadiusToken {
                        record(
                            .rawCornerRadius,
                            at: node,
                            message: "Use Radius.<token>.shape or .catbirdClip(.<token>) instead of RoundedRectangle(cornerRadius: \(exprText))."
                        )
                    } else if !hasContinuous {
                        record(
                            .rawCornerRadius,
                            at: node,
                            message: "RoundedRectangle must specify `style: .continuous` (or use `Radius.<token>.shape`)."
                        )
                    }
                } else if argument(named: "cornerSize", in: args) != nil {
                    record(
                        .rawCornerRadius,
                        at: node,
                        message: "Use Radius.<token>.shape or .catbirdClip(.<token>) instead of RoundedRectangle(cornerSize:)."
                    )
                }
            } else if ident == "UnevenRoundedRectangle" {
                let argsText = node.arguments.trimmedDescription
                if !argsText.contains("Radius.") {
                    record(
                        .rawCornerRadius,
                        at: node,
                        message: "Use Radius tokens for UnevenRoundedRectangle corner radii instead of raw literals."
                    )
                }
            }
        }

        if let member = node.calledExpression.as(MemberAccessExprSyntax.self) {
            let name = member.declName.baseName.text
            if Self.legacyCornerRadiusModifiers.contains(name) {
                record(
                    .rawCornerRadius,
                    at: node,
                    message: ".\(name)() is legacy/non-continuous; use .catbirdClip(.<token>) or .catbirdCard(...)."
                )
            } else if name == "rect", let crArg = argument(named: "cornerRadius", in: node.arguments) {
                let exprText = crArg.expression.trimmedDescription
                let isRadiusToken = exprText.contains("Radius.") || exprText.hasSuffix(".value")
                let hasContinuous = argument(named: "style", in: node.arguments)?.expression.trimmedDescription.contains(".continuous") == true
                if !isRadiusToken || !hasContinuous {
                    record(
                        .rawCornerRadius,
                        at: node,
                        message: "Use .catbirdClip(.<token>) / Radius.<token>.shape instead of .rect(cornerRadius: \(exprText))."
                    )
                }
            } else if name == "rect", argument(named: "topLeadingRadius", in: node.arguments) != nil || argument(named: "cornerRadii", in: node.arguments) != nil {
                if !node.arguments.trimmedDescription.contains("Radius.") {
                    record(
                        .rawCornerRadius,
                        at: node,
                        message: "Use Radius tokens instead of raw numeric radii in .rect(...)."
                    )
                }
            }
        }
    }

    private func checkSpacingAndPaddingCall(_ node: FunctionCallExprSyntax) {
        // 1. .padding(...)
        if let member = node.calledExpression.as(MemberAccessExprSyntax.self),
           member.declName.baseName.text == "padding"
        {
            for arg in node.arguments {
                if let val = numericLiteralValue(arg.expression) {
                    recordSpacingLiteral(val, at: arg.expression, context: ".padding(\(arg.expression.trimmedDescription))")
                }
            }
            return
        }

        // 2. VStack / HStack / LazyVStack / LazyHStack / Grid(spacing:)
        if let ident = calleeIdentifier(node), Self.layoutStackTypes.contains(ident) {
            for label in ["spacing", "horizontalSpacing", "verticalSpacing"] {
                if let spacingArg = argument(named: label, in: node.arguments),
                   let val = numericLiteralValue(spacingArg.expression)
                {
                    recordSpacingLiteral(val, at: spacingArg.expression, context: "\(ident)(\(label): \(spacingArg.expression.trimmedDescription))")
                }
            }
            return
        }

        // 3. EdgeInsets(top:leading:bottom:trailing:)
        if calleeIdentifier(node) == "EdgeInsets" {
            for arg in node.arguments {
                if let val = numericLiteralValue(arg.expression) {
                    let label = arg.label?.text ?? "edge"
                    recordSpacingLiteral(val, at: arg.expression, context: "EdgeInsets(\(label): \(arg.expression.trimmedDescription))")
                }
            }
        }
    }

    private func recordSpacingLiteral(_ rawValue: Double, at node: some SyntaxProtocol, context: String) {
        let value = abs(rawValue)
        if value == 0 { return }
        if isOnFourPointGrid(value) {
            record(
                .rawSpacing,
                at: node,
                message: "Raw spacing literal in \(context); use Space.<token> from CatbirdTokens."
            )
        } else {
            record(
                .offGridSpacing,
                at: node,
                message: "Off-4pt-grid spacing literal (\(formatNumber(rawValue))pt) in \(context); snap to Space.<token> (2/4/8/12/16/20/24/32/40/48/64)."
            )
        }
    }

    private func checkFontCall(_ node: FunctionCallExprSyntax) {
        if let member = node.calledExpression.as(MemberAccessExprSyntax.self) {
            let name = member.declName.baseName.text
            let baseText = member.base?.trimmedDescription

            // View.font(...) — bypasses .appFont(AppTextRole.*)
            if name == "font", member.base != nil, node.arguments.count == 1 {
                let firstArg = node.arguments.first!
                let argText = firstArg.expression.trimmedDescription
                if firstArg.label == nil && argText != "nil" {
                    record(
                        .rawFont,
                        at: node,
                        message: "Raw .font(\(truncate(argText, max: 40))) bypasses user font preferences; use .appFont(AppTextRole.*)."
                    )
                }
                return
            }

            // Font.system(...) / Font.custom(...) / Font.customSystemFont(...)
            if baseText == "Font", ["system", "custom", "customSystemFont"].contains(name) {
                // Skip if directly inside a `.font(...)` argument already flagged above
                if !isDirectArgumentOfModifier(node, named: "font") {
                    record(
                        .rawFont,
                        at: node,
                        message: "Raw Font.\(name)(...) bypasses FontManager; use .appFont(AppTextRole.*)."
                    )
                }
                return
            }

            // UIFont.* factories
            if baseText == "UIFont", Self.uiFontFactories.contains(name) {
                record(
                    .rawFont,
                    at: node,
                    message: "Raw UIFont.\(name)(...) bypasses user font preferences; use AppUIFont.font(...)."
                )
                return
            }

            // .fontWeight(...) or .bold() without .appFont in the modifier chain
            if (name == "fontWeight" && member.base != nil)
                || (name == "bold" && member.base != nil && !isExplicitlyFalseBooleanArg(node.arguments))
            {
                if !modifierChainContainsAppFont(node) {
                    record(
                        .rawFont,
                        at: node,
                        message: ".\(name)() without .appFont(...) causes font/weight divergence; set weight via .appFont(AppTextRole.*.weight(...))."
                    )
                }
                return
            }
        }

        // UIFont(name: ..., size: ...)
        if calleeIdentifier(node) == "UIFont", argument(named: "name", in: node.arguments) != nil {
            record(
                .rawFont,
                at: node,
                message: "Raw UIFont(name:size:) bypasses AppUIFont; use AppUIFont.font(...)."
            )
        }
    }

    private func checkColorCall(_ node: FunctionCallExprSyntax) {
        // Color(red:/white:/hue:/hex:) and UIColor(red:/white:/hue:)
        if let ident = calleeIdentifier(node), ident == "Color" || ident == "UIColor" {
            let labels = Set(node.arguments.compactMap { $0.label?.text })
            if !labels.isDisjoint(with: ["red", "white", "hue", "hex"]) {
                record(
                    .rawColor,
                    at: node,
                    message: "Raw \(ident)(\(labels.sorted().joined(separator: ":"))) hardcodes RGB/hex values; use CatbirdTheme or CatbirdBrand tokens."
                )
            }
            return
        }

        guard let member = node.calledExpression.as(MemberAccessExprSyntax.self) else { return }
        let name = member.declName.baseName.text

    // Deprecated SwiftUI `.foregroundColor(_:)` modifier
    if name == "foregroundColor", member.base != nil {
      record(
        .deprecatedForegroundColor,
        at: member.declName,
        message: "Deprecated .foregroundColor(_:) modifier; use .foregroundStyle(_:) instead."
      )
    }

        // Color-taking modifiers with shorthand raw colors like `.foregroundStyle(.blue)` / `.fill(.red)`
        if Self.colorBearingModifiers.contains(name) {
            for arg in node.arguments {
                if name == "shadow", arg.label?.text != "color" { continue }
                if let argMember = arg.expression.as(MemberAccessExprSyntax.self),
                   argMember.base == nil,
                   Self.rawColorNames.contains(argMember.declName.baseName.text)
                {
                    let colorName = argMember.declName.baseName.text
                    record(
                        .rawColor,
                        at: arg.expression,
                        message: "Raw shorthand .\(colorName) in .\(name)(...); use CatbirdTheme semantic color or Color.accentColor."
                    )
                }
            }
        }

        // Arbitrary .opacity(x) magic literals (skip visibility toggles 0 / 1)
        if name == "opacity", member.base != nil, let first = node.arguments.first, first.label == nil {
            if let val = numericLiteralValue(first.expression), val > 0, val < 1 {
                record(
                    .rawColor,
                    at: node,
                    message: "Magic literal .opacity(\(formatNumber(val))); use CatbirdTheme semantic opacity/border/surface tokens."
                )
            }
        }
    }

    private func checkMaterialCall(_ node: FunctionCallExprSyntax) {
        if let ident = calleeIdentifier(node), ident == "UIBlurEffect" || ident == "UIVibrancyEffect" {
            record(
                .legacyMaterial,
                at: node,
                message: "Legacy \(ident) bypasses iOS 26 Liquid Glass / True Black parity; use .catbirdGlass(...) or themed surfaces."
            )
            return
        }

    if let member = node.calledExpression.as(MemberAccessExprSyntax.self),
      member.base != nil,
      member.declName.baseName.text == "glassEffect"
    {
      record(
        .rawGlassEffect,
        at: node,
        message:
          "Direct .glassEffect(...) bypasses Reduce Transparency and True Black; "
          + "use .catbirdGlass(...) from AdaptiveGlassEffect.swift."
      )
      return
    }

        // Catch shorthand `.bar` ONLY inside background/foregroundStyle/toolbarBackground material slots
        if let member = node.calledExpression.as(MemberAccessExprSyntax.self),
           ["background", "foregroundStyle", "toolbarBackground"].contains(member.declName.baseName.text)
        {
            for arg in node.arguments {
                if let argMember = arg.expression.as(MemberAccessExprSyntax.self),
                   argMember.base == nil,
                   argMember.declName.baseName.text == "bar"
                {
                    record(
                        .legacyMaterial,
                        at: arg.expression,
                        message: "Legacy .bar material in .\(member.declName.baseName.text)(...); use .catbirdGlass(...) or themed surfaces."
                    )
                }
            }
        }
    }

    private func checkAnimationCall(_ node: FunctionCallExprSyntax) {
        if let ident = calleeIdentifier(node), ident == "withAnimation" {
            if let first = node.arguments.first {
                let text = first.expression.trimmedDescription
                if text != "nil" && !text.contains("Motion.") {
                    record(
                        .rawAnimation,
                        at: node,
                        message: "Raw withAnimation(\(truncate(text, max: 40))) bypasses Motion tokens and Reduce Motion; use Motion.withAnimation(Motion.<intent>, reduceMotion:)."
                    )
                }
            } else {
                record(
                    .rawAnimation,
                    at: node,
                    message: "Bare withAnimation { ... } bypasses Motion tokens and Reduce Motion; use Motion.withAnimation(Motion.<intent>, reduceMotion:)."
                )
            }
            return
        }

        guard let member = node.calledExpression.as(MemberAccessExprSyntax.self) else { return }
        let name = member.declName.baseName.text

        if name == "animation", member.base != nil, let first = node.arguments.first {
            let text = first.expression.trimmedDescription
            if text != "nil" && !text.contains("Motion.") {
                record(
                    .rawAnimation,
                    at: node,
                    message: "Raw .animation(\(truncate(text, max: 40)), ...) bypasses Motion tokens and Reduce Motion; use .catbirdAnimation(Motion.<intent>, value:)."
                )
            }
        } else if name == "animate", member.base?.trimmedDescription == "UIView" {
            record(
                .rawAnimation,
                at: node,
                message: "Raw UIView.animate(...) bypasses Motion tokens and Reduce Motion; respect UIAccessibility.isReduceMotionEnabled and Motion durations."
            )
        } else if name == "withAnimation", member.base?.trimmedDescription == "SwiftUI" {
            if let first = node.arguments.first {
                let text = first.expression.trimmedDescription
                if text != "nil" && !text.contains("Motion.") {
                    record(
                        .rawAnimation,
                        at: node,
                        message: "Raw SwiftUI.withAnimation(\(truncate(text, max: 40))) bypasses Motion tokens; use Motion.withAnimation(...)."
                    )
                }
            }
        }
    }

    private func checkLegacyDesignHelpersCall(_ node: FunctionCallExprSyntax) {
        guard let member = node.calledExpression.as(MemberAccessExprSyntax.self) else { return }
        let name = member.declName.baseName.text

        if member.base != nil, Self.legacyDesignHelpers.contains(name) {
            record(
                .legacyDesignTokens,
                at: node,
                message: "Legacy DesignTokens helper .\(name)() is deprecated; use CatbirdTokens / .appFont(AppTextRole.*)."
            )
            return
        }

        if name == "buttonStyle", member.base != nil, let first = node.arguments.first {
            let text = first.expression.trimmedDescription
            if text == ".bordered" || text == ".borderedProminent"
                || text == "BorderedButtonStyle()" || text == "BorderedProminentButtonStyle()"
            {
                record(
                    .legacyDesignTokens,
                    at: node,
                    message: "Legacy .buttonStyle(\(text)) diverges from Catbird capsule buttons; use .buttonStyle(.catbird(...))."
                )
            }
        }
    }

    /// Catches hand-rolled button chrome applying `.overlay(Circle().stroke(...))`,
    /// `.overlay(Capsule().stroke(...))`, `.background(Capsule().fill(...))`,
    /// `.background(Circle().fill(...))`, or `.background(..., in: Circle()/Capsule())`
    /// inside a `Button` (label closure OR outer modifier chain) instead of
    /// `.buttonStyle(.catbird(...))` or `CatbirdIconButton`.
    private func checkBespokeButtonChrome(_ node: FunctionCallExprSyntax) {
        // 1. Inside a non-Catbird Button body/label closure.
        if nonCatbirdButtonDepth > 0,
           let member = node.calledExpression.as(MemberAccessExprSyntax.self),
           member.base != nil
        {
            let modName = member.declName.baseName.text
            if (modName == "overlay" || modName == "background"),
               let pattern = bespokeChromePattern(in: node, modifierName: modName)
            {
                record(
                    .bespokeButtonChrome,
                    at: node,
                    message: "Hand-rolled button chrome (\(pattern)) inside Button; use .buttonStyle(.catbird(...)) or CatbirdIconButton."
                )
            }
        }

        // 2. Directly chained ON a Button's outer modifier chain (nonCatbirdButtonDepth == 0
        //    at the parent level, so there is no overlap with case 1).
        if !isBaseOfEnclosingModifierCall(node) {
            let chain = extractModifierChain(from: node)
            guard let rootCall = chain.rootCall, calleeIdentifier(rootCall) == "Button" else {
                return
            }
            let hasCatbirdStyle = chain.modifiers.contains { mod in
                mod.name == "buttonStyle" && mod.call.arguments.trimmedDescription.contains(".catbird")
            }
            guard !hasCatbirdStyle else { return }

            for mod in chain.modifiers where mod.name == "overlay" || mod.name == "background" {
                if let pattern = bespokeChromePattern(in: mod.call, modifierName: mod.name) {
                    record(
                        .bespokeButtonChrome,
                        at: mod.call,
                        message: "Hand-rolled button chrome (\(pattern)) on Button; use .buttonStyle(.catbird(...)) or CatbirdIconButton."
                    )
                }
            }
        }
    }

    private func bespokeChromePattern(
        in modifierCall: FunctionCallExprSyntax,
        modifierName: String
    ) -> String? {
        // Check SwiftUI `.background(..., in: Circle())` / `.background(..., in: Capsule())`
        if modifierName == "background",
           let inArg = argument(named: "in", in: modifierCall.arguments),
           let shapeName = pillOrCircleShapeName(inArg.expression)
        {
            return ".background(..., in: \(shapeName)())"
        }

        let allowFill = (modifierName == "background")
        let finder = BespokeChromeShapeFinder(allowFill: allowFill)
        finder.walk(modifierCall.arguments)
        if let trailing = modifierCall.trailingClosure {
            finder.walk(trailing)
        }
        for additional in modifierCall.additionalTrailingClosures {
            finder.walk(additional.closure)
        }
        guard let matched = finder.matchedPattern else { return nil }
        return ".\(modifierName)(\(matched))"
    }

    private func pillOrCircleShapeName(_ expr: ExprSyntax) -> String? {
        if let call = expr.as(FunctionCallExprSyntax.self),
           let ident = calleeIdentifier(call),
           ident == "Circle" || ident == "Capsule"
        {
            return ident
        }
        if let member = expr.as(MemberAccessExprSyntax.self),
           member.base == nil
        {
            let name = member.declName.baseName.text
            if name == "circle" { return "Circle" }
            if name == "capsule" { return "Capsule" }
        }
        return nil
    }

    private func enclosingChainContainsCatbirdButtonStyle(_ buttonCall: FunctionCallExprSyntax) -> Bool {
        var parent = buttonCall.parent
        while let p = parent {
            if let member = p.as(MemberAccessExprSyntax.self),
               let call = member.parent?.as(FunctionCallExprSyntax.self)
            {
                if member.declName.baseName.text == "buttonStyle",
                   call.arguments.trimmedDescription.contains(".catbird")
                {
                    return true
                }
                parent = call.parent
            } else {
                break
            }
        }
        return false
    }

    /// Flags interactive controls (`Button`, `Link`, `Menu`, or `.onTapGesture` chains)
    /// that clamp their own frame to `< 44pt` without compensating `minWidth`/`minHeight >= 44`,
    /// `ControlHeight.minHitTarget`, `.contentShape(...)`, or `.buttonStyle(.catbird(...))`.
    private func checkSmallTapTarget(_ node: FunctionCallExprSyntax) {
        // Only evaluate at the outermost call of a modifier chain to avoid duplicate diagnostics.
        guard !isBaseOfEnclosingModifierCall(node) else { return }

        let chain = extractModifierChain(from: node)
        let isInteractive = chain.isInteractiveRoot || chain.modifiers.contains { $0.name == "onTapGesture" }
        guard isInteractive else { return }

        // If chain adopts Catbird button style or explicitly expands hit target to >=44pt (or dynamic variable outer frame like ChatFAB's circleSize), it's safe.
        let hasOuterFrame = chain.modifiers.contains { $0.name == "frame" }
        let hasOuterPadding = chain.modifiers.contains { $0.name == "padding" }
        let hasSafeExpansion = chain.modifiers.contains { mod in
            if mod.name == "buttonStyle", mod.call.arguments.trimmedDescription.contains(".catbird") {
                return true
            }
            if mod.name == "frame" {
                let text = mod.call.arguments.trimmedDescription
                if text.contains("minHitTarget") { return true }
                let minW = argument(named: "minWidth", in: mod.call.arguments).flatMap { numericLiteralValue($0.expression) }
                let minH = argument(named: "minHeight", in: mod.call.arguments).flatMap { numericLiteralValue($0.expression) }
                if (minW ?? 0) >= 44 && (minH ?? 0) >= 44 { return true }
                if minW == nil, (minH ?? 0) >= 44 { return true }
                if minH == nil, (minW ?? 0) >= 44 { return true }
            }
            return false
        }
        if hasSafeExpansion { return }

        var flaggedOuter = false
        for mod in chain.modifiers where mod.name == "frame" {
            let w = argument(named: "width", in: mod.call.arguments).flatMap { numericLiteralValue($0.expression) }
            let h = argument(named: "height", in: mod.call.arguments).flatMap { numericLiteralValue($0.expression) }
            let smallW = w.map { $0 > 0 && $0 < 44 } ?? false
            let smallH = h.map { $0 > 0 && $0 < 44 } ?? false
            if smallW || smallH {
                flaggedOuter = true
                let dims = [
                    w.map { "width: \(formatNumber($0))" },
                    h.map { "height: \(formatNumber($0))" },
                ].compactMap { $0 }.joined(separator: ", ")
                record(
                    .smallTapTarget,
                    at: mod.call,
                    message: "Interactive control clamped below 44pt minimum tap target (.frame(\(dims))); add .frame(minWidth: ControlHeight.minHitTarget, minHeight: ControlHeight.minHitTarget) or use CatbirdIconButton."
                )
            }
        }

        // Also inspect a Button's label closure when the Button itself has no outer .frame() or .padding():
        // e.g. `Button { ... } label: { Image(...).frame(width: 40, height: 40) }`.
        if !flaggedOuter, !hasOuterFrame, !hasOuterPadding,
           let rootCall = chain.rootCall,
           calleeIdentifier(rootCall) == "Button",
           let labelClosure = buttonLabelClosure(rootCall),
           labelClosure.statements.count == 1,
           let singleExpr = labelClosure.statements.first?.item.as(ExprSyntax.self),
           let labelCall = singleExpr.as(FunctionCallExprSyntax.self)
        {
            let labelChain = extractModifierChain(from: labelCall)
            let labelHasSafeExpansion = labelChain.modifiers.contains { mod in
                guard mod.name == "frame" else { return false }
                let text = mod.call.arguments.trimmedDescription
                if text.contains("minHitTarget") { return true }
                let minW = argument(named: "minWidth", in: mod.call.arguments).flatMap { numericLiteralValue($0.expression) }
                let minH = argument(named: "minHeight", in: mod.call.arguments).flatMap { numericLiteralValue($0.expression) }
                return (minW ?? 0) >= 44 || (minH ?? 0) >= 44
            }
            if !labelHasSafeExpansion {
                for mod in labelChain.modifiers where mod.name == "frame" {
                    let w = argument(named: "width", in: mod.call.arguments).flatMap { numericLiteralValue($0.expression) }
                    let h = argument(named: "height", in: mod.call.arguments).flatMap { numericLiteralValue($0.expression) }
                    let smallW = w.map { $0 > 0 && $0 < 44 } ?? false
                    let smallH = h.map { $0 > 0 && $0 < 44 } ?? false
                    if smallW || smallH {
                        let dims = [
                            w.map { "width: \(formatNumber($0))" },
                            h.map { "height: \(formatNumber($0))" },
                        ].compactMap { $0 }.joined(separator: ", ")
                        record(
                            .smallTapTarget,
                            at: mod.call,
                            message: "Button label clamped below 44pt without outer hit-target expansion (.frame(\(dims))); expand to >=44pt or use CatbirdIconButton."
                        )
                    }
                }
            }
        }
    }

    private func buttonLabelClosure(_ buttonCall: FunctionCallExprSyntax) -> ClosureExprSyntax? {
        if let labelTrailing = buttonCall.additionalTrailingClosures.first(where: { $0.label.text == "label" }) {
            return labelTrailing.closure
        }
        // `Button(action: ...) { <label> }` — single trailing closure is the label when `action:` is an argument
        if let trailing = buttonCall.trailingClosure,
           argument(named: "action", in: buttonCall.arguments) != nil
        {
            return trailing
        }
        return nil
    }

    // MARK: - Raw Error Copy Check (raw_error_copy)

    private func registerIfUserFacingDomainError(name: String, inheritanceClause: InheritanceClauseSyntax?) {
        guard let inheritanceClause else { return }
        for inherited in inheritanceClause.inheritedTypes {
            let typeText = inherited.type.trimmedDescription
            if typeText == "UserFacingLocalizedError" || typeText.hasSuffix(".UserFacingLocalizedError") {
                approvedDomainErrorTypes.insert(name)
                if let shortName = name.split(separator: ".").last {
                    approvedDomainErrorTypes.insert(String(shortName))
                }
            }
        }
    }

    private func baseTypeName(from type: TypeSyntax) -> String {
        if let optional = type.as(OptionalTypeSyntax.self) {
            return baseTypeName(from: optional.wrappedType)
        }
        if let implicitlyUnwrapped = type.as(ImplicitlyUnwrappedOptionalTypeSyntax.self) {
            return baseTypeName(from: implicitlyUnwrapped.wrappedType)
        }
        if let someOrAny = type.as(SomeOrAnyTypeSyntax.self) {
            return baseTypeName(from: someOrAny.constraint)
        }
        return type.trimmedDescription
    }

    private func isApprovedDomainErrorVar(_ name: String) -> Bool {
        for frame in approvedDomainErrorVarsStack.reversed() {
            if frame.contains(name) {
                return true
            }
        }
        return false
    }

    private func isApprovedDomainErrorExpression(_ expr: ExprSyntax?) -> Bool {
        guard let expr else { return false }
        if let optionalChain = expr.as(OptionalChainingExprSyntax.self) {
            return isApprovedDomainErrorExpression(optionalChain.expression)
        }
        if let forceUnwrap = expr.as(ForceUnwrapExprSyntax.self) {
            return isApprovedDomainErrorExpression(forceUnwrap.expression)
        }
        if let tuple = expr.as(TupleExprSyntax.self), tuple.elements.count == 1, let only = tuple.elements.first {
            return isApprovedDomainErrorExpression(only.expression)
        }
        if let asExpr = expr.as(AsExprSyntax.self) {
            return approvedDomainErrorTypes.contains(baseTypeName(from: asExpr.type))
        }
        if let seq = expr.as(SequenceExprSyntax.self) {
            for elem in seq.elements {
                if let asExpr = elem.as(UnresolvedAsExprSyntax.self) {
                    _ = asExpr
                    // Check the following type expression in the sequence
                    if let idx = seq.elements.firstIndex(of: elem) {
                        let nextIdx = seq.elements.index(after: idx)
                        if nextIdx < seq.elements.endIndex,
                           let typeExpr = seq.elements[nextIdx].as(TypeExprSyntax.self),
                           approvedDomainErrorTypes.contains(baseTypeName(from: typeExpr.type))
                        {
                            return true
                        }
                    }
                }
            }
        }
        if let ref = expr.as(DeclReferenceExprSyntax.self) {
            return isApprovedDomainErrorVar(ref.baseName.text) || approvedDomainErrorTypes.contains(ref.baseName.text)
        }
        if let member = expr.as(MemberAccessExprSyntax.self) {
            if let base = member.base {
                let baseText = base.trimmedDescription
                if approvedDomainErrorTypes.contains(baseText) {
                    return true
                }
                if isApprovedDomainErrorExpression(base) {
                    return true
                }
            }
        }
        if let call = expr.as(FunctionCallExprSyntax.self) {
            if let ident = calleeIdentifier(call), approvedDomainErrorTypes.contains(ident) {
                return true
            }
            if let member = call.calledExpression.as(MemberAccessExprSyntax.self),
               isApprovedDomainErrorExpression(member.base)
            {
                return true
            }
        }
        return false
    }

    private func checkRawErrorCopy(_ node: MemberAccessExprSyntax) {
        guard previewDepth == 0 else { return }
        guard !isApprovedDomainErrorExpression(node.base) else { return }
        guard !isInsideLoggingOrDiagnosticCall(node) else { return }
        guard !isNonUIControlFlowOrInspection(node) else { return }

        if let sinkContext = rawErrorCopySinkContext(for: node) {
            record(
                .rawErrorCopy,
                at: node,
                message: "Avoid exposing raw `error.localizedDescription` in \(sinkContext); use `UserFacingError.message(for:action:)` or `ErrorStateView` (and log the raw error via `os.Logger`)."
            )
        }
    }

    private func isInsideLoggingOrDiagnosticCall(_ node: MemberAccessExprSyntax) -> Bool {
        var current = node.parent
        while let parent = current {
            if let call = parent.as(FunctionCallExprSyntax.self) {
                if let ident = calleeIdentifier(call), Self.loggingFreeFunctions.contains(ident) {
                    return true
                }
                if let member = call.calledExpression.as(MemberAccessExprSyntax.self) {
                    let methodName = member.declName.baseName.text
                    let baseLower = (member.base?.trimmedDescription ?? "").lowercased()
                    if Self.loggingMethodNames.contains(methodName) && baseLower.contains("log") {
                        return true
                    }
                }
            }
            if parent.is(CodeBlockItemSyntax.self) || parent.is(FunctionDeclSyntax.self) {
                break
            }
            current = parent.parent
        }
        return false
    }

    private func isNonUIControlFlowOrInspection(_ node: MemberAccessExprSyntax) -> Bool {
        // Direct string inspection like `error.localizedDescription.contains("cancelled")`
        if let parentMember = node.parent?.as(MemberAccessExprSyntax.self),
           parentMember.base?.id == node.id,
           Self.nonUIStringInspectionMethods.contains(parentMember.declName.baseName.text)
        {
            return true
        }

        // Used inside an `if`/`guard`/`while` condition or `switch` subject/case (without being inside a UI sink)
        var current = node.parent
        while let parent = current {
            if let call = parent.as(FunctionCallExprSyntax.self) {
                if let ident = calleeIdentifier(call), Self.uiErrorSinkTypes.contains(ident) || ident == "String" {
                    return false
                }
            }
            if parent.is(ConditionElementSyntax.self) || parent.is(SwitchCaseLabelSyntax.self) {
                return true
            }
            if parent.is(CodeBlockSyntax.self) || parent.is(ClosureExprSyntax.self) {
                break
            }
            current = parent.parent
        }
        return false
    }

    private func rawErrorCopySinkContext(for node: MemberAccessExprSyntax) -> String? {
        var current: Syntax? = Syntax(node)
        while let parent = current?.parent {
            // 1. String(localized: "...\(error.localizedDescription)...")
            if let call = parent.as(FunctionCallExprSyntax.self),
               calleeIdentifier(call) == "String",
               let localizedArg = argument(named: "localized", in: call.arguments),
               isDescendant(node, of: localizedArg)
            {
                return "`String(localized:)`"
            }

            // 2. Passed directly to SwiftUI / UI components (Text, Label, CatbirdNotice, ToastItem, etc.)
            if let call = parent.as(FunctionCallExprSyntax.self) {
                if let ident = calleeIdentifier(call), Self.uiErrorSinkTypes.contains(ident) {
                    return "`\(ident)`"
                }
                if let member = call.calledExpression.as(MemberAccessExprSyntax.self) {
                    let methodName = member.declName.baseName.text
                    if Self.uiErrorSinkTypes.contains(methodName) {
                        return "`\(methodName)`"
                    }
                }
            }

            // 3. Assigned to a UI state property (`errorMessage = error.localizedDescription`, `state = .failed(...)`, etc.)
            if let seq = parent.as(SequenceExprSyntax.self) {
                let elements = Array(seq.elements)
                for i in 0..<elements.count {
                    guard elements[i].is(AssignmentExprSyntax.self), i > 0, i + 1 < elements.count else { continue }
                    let rhsContainsNode = elements[(i + 1)...].contains { isDescendant(node, of: $0) }
                    if rhsContainsNode, let lhsName = assignmentTargetIdentifier(elements[i - 1]) {
                        if isUIErrorStatePropertyName(lhsName) {
                            return "UI state assignment `\(lhsName)`"
                        }
                    }
                }
            }

            // 4. Local UI error message variable (`let errorMessage = error.localizedDescription`)
            if let binding = parent.as(PatternBindingSyntax.self),
               let initClause = binding.initializer,
               isDescendant(node, of: initClause),
               let ident = binding.pattern.as(IdentifierPatternSyntax.self)?.identifier.text,
               Self.uiLocalVarExactNames.contains(ident)
            {
                return "UI message variable `\(ident)`"
            }

            // 5. Returning a `.failed(...)` or `.error(...)` UI state case
            if let ret = parent.as(ReturnStmtSyntax.self),
               let expr = ret.expression,
               let call = expr.as(FunctionCallExprSyntax.self),
               let member = call.calledExpression.as(MemberAccessExprSyntax.self),
               member.base == nil,
               ["failed", "error"].contains(member.declName.baseName.text)
            {
                return "UI error state `.\(member.declName.baseName.text)(...)`"
            }

            // Stop walking past enclosing statement/function boundaries (but allow closures inside assignments/calls)
            if parent.is(FunctionDeclSyntax.self) || parent.is(AccessorDeclSyntax.self) {
                break
            }
            current = parent
        }
        return nil
    }

    private func isDescendant(_ node: some SyntaxProtocol, of ancestor: some SyntaxProtocol) -> Bool {
        var cur: Syntax? = Syntax(node)
        while let c = cur {
            if c.id == ancestor.id {
                return true
            }
            cur = c.parent
        }
        return false
    }

    private func assignmentTargetIdentifier(_ expr: ExprSyntax) -> String? {
        if let ref = expr.as(DeclReferenceExprSyntax.self) {
            return ref.baseName.text
        }
        if let member = expr.as(MemberAccessExprSyntax.self) {
            return member.declName.baseName.text
        }
        return nil
    }

    private func isUIErrorStatePropertyName(_ name: String) -> Bool {
        let lower = name.lowercased()
        for excluded in Self.nonUIVariableSubstrings {
            if lower.contains(excluded) {
                return false
            }
        }
        if Self.uiErrorStateExactNames.contains(lower) {
            return true
        }
        return Self.uiErrorStateSubstrings.contains { lower.contains($0) }
    }

    // MARK: - AST Helpers

    private struct ModifierStep {
        let name: String
        let call: FunctionCallExprSyntax
    }

    private struct ModifierChain {
        let isInteractiveRoot: Bool
        let rootCall: FunctionCallExprSyntax?
        let modifiers: [ModifierStep]
    }

    private func isBaseOfEnclosingModifierCall(_ node: FunctionCallExprSyntax) -> Bool {
        guard let parentMember = node.parent?.as(MemberAccessExprSyntax.self),
              parentMember.base?.id == node.id,
              parentMember.parent?.is(FunctionCallExprSyntax.self) == true
        else {
            return false
        }
        return true
    }

    private func extractModifierChain(from outermost: FunctionCallExprSyntax) -> ModifierChain {
        var steps: [ModifierStep] = []
        var current: ExprSyntax = ExprSyntax(outermost)
        var isInteractiveRoot = false
        var rootCall: FunctionCallExprSyntax? = nil

        while let call = current.as(FunctionCallExprSyntax.self) {
            if let member = call.calledExpression.as(MemberAccessExprSyntax.self),
               let base = member.base
            {
                steps.append(ModifierStep(name: member.declName.baseName.text, call: call))
                current = base
            } else {
                rootCall = call
                if let ident = calleeIdentifier(call), Self.interactiveRootTypes.contains(ident) {
                    isInteractiveRoot = true
                }
                break
            }
        }

        return ModifierChain(isInteractiveRoot: isInteractiveRoot, rootCall: rootCall, modifiers: steps)
    }

    private func modifierChainContainsAppFont(_ node: FunctionCallExprSyntax) -> Bool {
        // Walk inward (bases)
        var cur: ExprSyntax? = ExprSyntax(node)
        while let expr = cur, let call = expr.as(FunctionCallExprSyntax.self) {
            if let member = call.calledExpression.as(MemberAccessExprSyntax.self) {
                let name = member.declName.baseName.text
                if name == "appFont" || name.hasPrefix("app") && ["appBody", "appHeadline", "appTitle", "appCaption", "appSubheadline", "appFootnote", "appCallout"].contains(name) {
                    return true
                }
                cur = member.base
            } else {
                break
            }
        }

        // Walk outward (enclosing chained modifiers)
        var parent = node.parent
        while let p = parent {
            if let member = p.as(MemberAccessExprSyntax.self),
               let call = member.parent?.as(FunctionCallExprSyntax.self)
            {
                let name = member.declName.baseName.text
                if name == "appFont" || ["appBody", "appHeadline", "appTitle", "appCaption", "appSubheadline", "appFootnote", "appCallout"].contains(name) {
                    return true
                }
                parent = call.parent
            } else {
                break
            }
        }
        return false
    }

    private func isDirectArgumentOfModifier(_ node: FunctionCallExprSyntax, named modifierName: String) -> Bool {
        guard let labeled = node.parent?.as(LabeledExprSyntax.self),
              let argList = labeled.parent?.as(LabeledExprListSyntax.self),
              let call = argList.parent?.as(FunctionCallExprSyntax.self),
              let member = call.calledExpression.as(MemberAccessExprSyntax.self)
        else {
            return false
        }
        return member.declName.baseName.text == modifierName
    }

    private func isExplicitlyFalseBooleanArg(_ args: LabeledExprListSyntax) -> Bool {
        guard args.count == 1, let first = args.first else { return false }
        return first.expression.trimmedDescription == "false"
    }

    private func calleeIdentifier(_ node: FunctionCallExprSyntax) -> String? {
        if let ref = node.calledExpression.as(DeclReferenceExprSyntax.self) {
            return ref.baseName.text
        }
        if let gen = node.calledExpression.as(GenericSpecializationExprSyntax.self),
           let ref = gen.expression.as(DeclReferenceExprSyntax.self)
        {
            return ref.baseName.text
        }
        return nil
    }

    private func argument(named label: String, in arguments: LabeledExprListSyntax) -> LabeledExprSyntax? {
        arguments.first { $0.label?.text == label }
    }

    private func numericLiteralValue(_ expr: ExprSyntax) -> Double? {
        if let intLit = expr.as(IntegerLiteralExprSyntax.self) {
            return Double(intLit.literal.text.replacingOccurrences(of: "_", with: ""))
        }
        if let floatLit = expr.as(FloatLiteralExprSyntax.self) {
            return Double(floatLit.literal.text.replacingOccurrences(of: "_", with: ""))
        }
        if let prefix = expr.as(PrefixOperatorExprSyntax.self) {
            let op = prefix.operator.text
            if op == "-", let inner = numericLiteralValue(prefix.expression) {
                return -inner
            }
            if op == "+", let inner = numericLiteralValue(prefix.expression) {
                return inner
            }
        }
        return nil
    }

    private func isOnFourPointGrid(_ value: Double) -> Bool {
        if value == 0 || value == 2 { return true }
        let rem = value.truncatingRemainder(dividingBy: 4)
        return abs(rem) < 1e-9 || abs(rem - 4) < 1e-9
    }

    private func formatNumber(_ value: Double) -> String {
        if value.rounded() == value {
            return String(Int(value))
        }
        return String(value)
    }

    private func truncate(_ s: String, max: Int) -> String {
        let compact = s.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "  ", with: " ")
        if compact.count <= max { return compact }
        return String(compact.prefix(max)) + "…"
    }

    // MARK: - Obsolete Availability Enforcement

    private struct OSVersion: Comparable {
        let major: Int
        let minor: Int
        let patch: Int

        static func parse(_ text: String) -> OSVersion? {
            let parts = text.split(separator: ".").compactMap { Int($0) }
            guard !parts.isEmpty else { return nil }
            return OSVersion(
                major: parts[0],
                minor: parts.count > 1 ? parts[1] : 0,
                patch: parts.count > 2 ? parts[2] : 0
            )
        }

        static func < (lhs: OSVersion, rhs: OSVersion) -> Bool {
            if lhs.major != rhs.major { return lhs.major < rhs.major }
            if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
            return lhs.patch < rhs.patch
        }
    }

    private static let iOSDeploymentFloor = OSVersion(major: 18, minor: 0, patch: 0)
    private static let macOSDeploymentFloor = OSVersion(major: 15, minor: 6, patch: 0)

    private var ignoresMacCatalystAvailability: Bool {
        let normalized = file.replacingOccurrences(of: "\\", with: "/")
        return normalized.hasPrefix("Catbird/")
            || normalized.hasPrefix("NotificationServiceExtension/")
    }

    private func checkAvailabilityArguments(
        _ arguments: AvailabilityArgumentListSyntax,
        at node: some SyntaxProtocol,
        keyword: String
    ) {
        var sawPlatformVersion = false
        var hasFutureVersion = false

        for element in arguments {
            switch element.argument {
            case .availabilityLabeledArgument:
                // Non-OS availability metadata (deprecated:, introduced:, obsoleted:, renamed:, message:)
                return
            case .token(let token):
                if token.text == "*" {
                    continue
                }
                // Bare keyword like deprecated / unavailable / noasync, or unversioned platform name
                return
            case .availabilityVersionRestriction(let platformVersion):
                guard let versionText = platformVersion.version?.trimmedDescription,
                      let version = OSVersion.parse(versionText)
                else {
                    // Platform without version (e.g. `@available(iOS, unavailable)`)
                    return
                }
                sawPlatformVersion = true
                let platform = platformVersion.platform.text
                switch platform {
                case "iOS", "iOSApplicationExtension":
                    if version > Self.iOSDeploymentFloor {
                        hasFutureVersion = true
                    }
                case "macOS", "macOSApplicationExtension":
                    if version > Self.macOSDeploymentFloor {
                        hasFutureVersion = true
                    }
                case "macCatalyst", "macCatalystApplicationExtension":
                    if !ignoresMacCatalystAvailability, version > Self.iOSDeploymentFloor {
                        hasFutureVersion = true
                    }
                case "anyAppleOS":
                    if version > Self.iOSDeploymentFloor {
                        hasFutureVersion = true
                    }
                case "tvOS", "watchOS", "visionOS",
                     "tvOSApplicationExtension", "watchOSApplicationExtension", "visionOSApplicationExtension":
                    // Not targeted by Catbird; does not justify keeping an otherwise-obsolete guard
                    break
                default:
                    // Unknown platform — preserve conservatively
                    hasFutureVersion = true
                }
            }
        }

        guard sawPlatformVersion, !hasFutureVersion else { return }

        let argsText = truncate(arguments.trimmedDescription, max: 60)
        if keyword == "@available" {
            record(
                .obsoleteAvailability,
                at: node,
                message: "Obsolete @available(\(argsText)) is redundant under Catbird's deployment targets (iOS 18.0, macOS 15.6); remove the annotation."
            )
        } else {
            record(
                .obsoleteAvailability,
                at: node,
                message: "Obsolete \(keyword)(\(argsText)) is always satisfied by Catbird's deployment targets (iOS 18.0, macOS 15.6); unwrap the check and remove dead fallback branches."
            )
        }
    }

    // MARK: - Unguarded PreviewProvider Enforcement

    private func checkPreviewProviderGuard(
        name: String,
        inheritanceClause: InheritanceClauseSyntax?,
        at node: some SyntaxProtocol
    ) {
        guard let inheritanceClause else { return }
        let conformsToPreviewProvider = inheritanceClause.inheritedTypes.contains { inherited in
            let typeText = inherited.type.trimmedDescription
            return typeText == "PreviewProvider" || typeText == "SwiftUI.PreviewProvider"
        }
        guard conformsToPreviewProvider else { return }
        if !isEnclosedInDebugDirective(Syntax(node)) {
            record(
                .unguardedPreviewProvider,
                at: node,
                message: "PreviewProvider '\(name)' must be enclosed in `#if DEBUG` so preview-only code does not ship in Release builds."
            )
        }
    }

    private func isEnclosedInDebugDirective(_ syntax: Syntax) -> Bool {
        var current = syntax.parent
        while let node = current {
            if let clause = node.as(IfConfigClauseSyntax.self) {
                let keyword = clause.poundKeyword.text
                if (keyword == "#if" || keyword == "#elseif"),
                   let condition = clause.condition,
                   conditionRequiresDebug(condition)
                {
                    return true
                }
            }
            current = node.parent
        }
        return false
    }

    private func conditionRequiresDebug(_ expr: ExprSyntax) -> Bool {
        if let declRef = expr.as(DeclReferenceExprSyntax.self) {
            return declRef.baseName.text == "DEBUG"
        }
        if let tuple = expr.as(TupleExprSyntax.self),
           tuple.elements.count == 1,
           let only = tuple.elements.first
        {
            return conditionRequiresDebug(only.expression)
        }
        if let infix = expr.as(InfixOperatorExprSyntax.self) {
            let op = infix.operator.trimmedDescription
            if op == "&&" {
                return conditionRequiresDebug(infix.leftOperand) || conditionRequiresDebug(infix.rightOperand)
            }
            if op == "||" {
                return conditionRequiresDebug(infix.leftOperand) && conditionRequiresDebug(infix.rightOperand)
            }
            return false
        }
        if let seq = expr.as(SequenceExprSyntax.self) {
            let elements = Array(seq.elements)
            guard !elements.isEmpty else { return false }
            // Split by `||` (lower precedence than `&&`); every OR-branch must require DEBUG.
            var orBranches: [[ExprSyntax]] = [[]]
            for elem in elements {
                if let binOp = elem.as(BinaryOperatorExprSyntax.self), binOp.operator.text == "||" {
                    orBranches.append([])
                } else {
                    orBranches[orBranches.count - 1].append(elem)
                }
            }
            return orBranches.allSatisfy { branch in
                // Within an AND-chain (no `||`), at least one operand must require DEBUG.
                var sawUnsupportedOp = false
                var hasDebug = false
                for elem in branch {
                    if let binOp = elem.as(BinaryOperatorExprSyntax.self) {
                        if binOp.operator.text != "&&" {
                            sawUnsupportedOp = true
                        }
                        continue
                    }
                    if conditionRequiresDebug(elem) {
                        hasDebug = true
                    }
                }
                return !sawUnsupportedOp && hasDebug
            }
        }
        return false
    }
}

/// Inspects an `.overlay(...)` or `.background(...)` subtree for bespoke
/// `Circle().stroke(...)` / `Capsule().stroke(...)` / `Circle().fill(...)` / `Capsule().fill(...)` chrome.
private final class BespokeChromeShapeFinder: SyntaxVisitor {
    let allowFill: Bool
    private(set) var matchedPattern: String?

    init(allowFill: Bool) {
        self.allowFill = allowFill
        super.init(viewMode: .sourceAccurate)
    }

    override func visit(_ node: FunctionCallExprSyntax) -> SyntaxVisitorContinueKind {
        if matchedPattern != nil { return .skipChildren }
        if let member = node.calledExpression.as(MemberAccessExprSyntax.self) {
            let method = member.declName.baseName.text
            let isStroke = (method == "stroke" || method == "strokeBorder")
            let isFill = allowFill && method == "fill"
            if isStroke || isFill, let shapeName = rootCircleOrCapsuleName(member.base) {
                matchedPattern = "\(shapeName)().\(method)(...)"
                return .skipChildren
            }
        }
        return .visitChildren
    }

    private func rootCircleOrCapsuleName(_ expr: ExprSyntax?) -> String? {
        var current = expr
        while let cur = current {
            if let call = cur.as(FunctionCallExprSyntax.self) {
                if let ref = call.calledExpression.as(DeclReferenceExprSyntax.self),
                   ref.baseName.text == "Circle" || ref.baseName.text == "Capsule"
                {
                    return ref.baseName.text
                }
                if let member = call.calledExpression.as(MemberAccessExprSyntax.self) {
                    current = member.base
                    continue
                }
            }
            break
        }
        return nil
    }
}
