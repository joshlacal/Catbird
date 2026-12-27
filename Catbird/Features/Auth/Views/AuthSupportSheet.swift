//
//  AuthSupportSheet.swift
//  Catbird
//
//  Shared support report sheet request and presentation helper for auth views.
//

import SwiftUI

struct AuthSupportSheetRequest: Identifiable, Equatable, Sendable {
  let id: UUID
  let initialNotes: String

  init(id: UUID = UUID(), initialContext: String? = nil) {
    self.id = id
    self.initialNotes = Self.redactedNotes(from: initialContext)
  }

  static func redactedNotes(from initialContext: String?) -> String {
    let trimmed = initialContext?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return trimmed.isEmpty ? "" : DiagnosticBundleRedactor.redact(trimmed)
  }

  @MainActor
  func makeSupportReportSheet(mlsRuntimeAllowed: Bool) -> SupportReportSheet {
    SupportReportSheet(
      mlsRuntimeAllowed: mlsRuntimeAllowed,
      initialCategory: .account,
      initialNotes: initialNotes
    )
  }
}

extension View {
  func authSupportReportSheet(
    item: Binding<AuthSupportSheetRequest?>,
    mlsRuntimeAllowed: Bool
  ) -> some View {
    sheet(item: item) { request in
      request.makeSupportReportSheet(mlsRuntimeAllowed: mlsRuntimeAllowed)
    }
  }
}
