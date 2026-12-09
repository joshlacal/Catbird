import SwiftDiagnostics
import SwiftSyntax
import SwiftSyntaxMacros

struct CatbirdMacroDiagnostic: DiagnosticMessage, Error {
  let message: String
  let diagnosticID: MessageID
  let severity: DiagnosticSeverity

  init(id: String, message: String, severity: DiagnosticSeverity = .error) {
    self.diagnosticID = MessageID(domain: "CatbirdMacros", id: id)
    self.message = message
    self.severity = severity
  }
}

func emitMacroError(
  _ message: String,
  id: String,
  at node: some SyntaxProtocol,
  in context: some MacroExpansionContext
) {
  context.diagnose(
    Diagnostic(
      node: Syntax(node),
      message: CatbirdMacroDiagnostic(id: id, message: message, severity: .error)
    )
  )
}
