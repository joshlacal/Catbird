//
//  ErrorStateView+SupportReport.swift
//  Catbird
//
//  Built-in Report a Problem handoff, category inference, and redacted failure
//  context payload for ErrorStateView.
//

import Foundation
import SwiftUI

/// Identifiable request payload used by `ErrorStateView` to present `SupportReportSheet`
/// with an inferred problem category and redacted failure context.
struct ErrorSupportSheetRequest: Identifiable, Equatable, Sendable {
  let id: UUID
  let category: DiagnosticProblemCategory
  let defaultIncludeMLSDiagnostics: Bool
  let initialNotes: String

  init(
    id: UUID = UUID(),
    category: DiagnosticProblemCategory,
    defaultIncludeMLSDiagnostics: Bool = false,
    initialNotes: String
  ) {
    self.id = id
    self.category = category
    self.defaultIncludeMLSDiagnostics = defaultIncludeMLSDiagnostics
    self.initialNotes = initialNotes
  }

  @MainActor
  func makeSupportReportSheet(mlsRuntimeAllowed: Bool) -> SupportReportSheet {
    SupportReportSheet(
      mlsRuntimeAllowed: mlsRuntimeAllowed,
      initialCategory: category,
      defaultIncludeMLSDiagnostics: defaultIncludeMLSDiagnostics,
      initialNotes: initialNotes
    )
  }

  static func make(
    id: UUID = UUID(),
    title: String?,
    action: String?,
    error: Error?,
    serverTarget: UserFacingError.ServerTarget?,
    supportCategory: DiagnosticProblemCategory?
  ) -> ErrorSupportSheetRequest {
    let category = inferCategory(
      supportCategory: supportCategory,
      serverTarget: serverTarget,
      error: error,
      action: action,
      title: title
    )
    let notes = redactedNotes(
      title: title,
      action: action,
      error: error,
      serverTarget: serverTarget
    )
    return ErrorSupportSheetRequest(
      id: id,
      category: category,
      defaultIncludeMLSDiagnostics: category == .encryptedChat,
      initialNotes: notes
    )
  }

  static func inferCategory(
    supportCategory: DiagnosticProblemCategory? = nil,
    serverTarget: UserFacingError.ServerTarget? = nil,
    error: Error? = nil,
    action: String? = nil,
    title: String? = nil
  ) -> DiagnosticProblemCategory {
    if let supportCategory {
      return supportCategory
    }
    if serverTarget == .chat {
      return .encryptedChat
    }
    if let error {
      if UserFacingError.kind(of: error) == .signInRequired || error is AuthenticationError {
        return .account
      }
    }
    if let textCategory = inferredCategoryFromText(action: action, title: title) {
      return textCategory
    }
    if serverTarget == .appView {
      return .sync
    }
    if let error {
      switch UserFacingError.kind(of: error) {
      case .offline, .timedOut, .rateLimited, .server:
        return .sync
      case .signInRequired:
        return .account
      case .notFound, .notAllowed, .cancelled, .other:
        return .general
      }
    }
    return .general
  }

  static func redactedNotes(
    title: String?,
    action: String?,
    error: Error?,
    serverTarget: UserFacingError.ServerTarget?
  ) -> String {
    var lines: [String] = []
    if let cleanTitle = trimmedNonEmpty(title) {
      lines.append("Screen: \(cleanTitle)")
    }
    if let cleanAction = trimmedNonEmpty(action) {
      lines.append("Action: \(cleanAction)")
    }
    if let error {
      lines.append("Error Kind: \(errorKindLabel(for: UserFacingError.kind(of: error)))")
    }
    if let serverTarget {
      lines.append("Server Target: \(serverTargetLabel(for: serverTarget))")
    }
    let summary = lines.joined(separator: "\n")
    return summary.isEmpty ? "" : DiagnosticBundleRedactor.redact(summary)
  }

  // MARK: - Private Helpers

  private static let notificationKeywords: Set<String> = [
    "notification", "notifications", "mention", "mentions"
  ]

  private static let chatKeywords: Set<String> = [
    "chat", "chats", "message", "messages", "conversation", "conversations", "mls", "encrypted", "dm", "dms"
  ]

  private static let feedKeywords: Set<String> = [
    "feed", "feeds", "timeline", "post", "posts", "thread", "threads",
    "bookmark", "bookmarks", "list", "lists", "repost", "reposts",
    "like", "likes", "quote", "quotes", "hashtag", "topic"
  ]

  private static let accountKeywords: Set<String> = [
    "account", "accounts", "login", "auth", "authentication", "session", "password", "oauth"
  ]

  private static let syncKeywords: Set<String> = [
    "sync", "refresh", "fetch"
  ]

  private static func inferredCategoryFromText(
    action: String?,
    title: String?
  ) -> DiagnosticProblemCategory? {
    let combined = [action, title].compactMap { trimmedNonEmpty($0) }.joined(separator: " ")
    guard !combined.isEmpty else { return nil }

    let lowercased = combined.lowercased()
    let words = Set(lowercased.split { !$0.isLetter && !$0.isNumber }.map(String.init))

    if !words.isDisjoint(with: notificationKeywords) {
      return .notifications
    }
    if !words.isDisjoint(with: chatKeywords) {
      return .encryptedChat
    }
    if !words.isDisjoint(with: feedKeywords) || lowercased.contains("starter pack") {
      return .feed
    }
    if !words.isDisjoint(with: accountKeywords) || lowercased.contains("sign in") {
      return .account
    }
    if !words.isDisjoint(with: syncKeywords) {
      return .sync
    }
    return nil
  }

  private static func trimmedNonEmpty(_ value: String?) -> String? {
    guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
      return nil
    }
    return trimmed
  }

  private static func errorKindLabel(for kind: UserFacingError.Kind) -> String {
    switch kind {
    case .cancelled: return "Cancelled"
    case .offline: return "Offline"
    case .timedOut: return "Timed Out"
    case .rateLimited: return "Rate Limited"
    case .notFound: return "Not Found"
    case .notAllowed: return "Not Allowed"
    case .signInRequired: return "Sign In Required"
    case .server: return "Server Error"
    case .other: return "Unexpected Error"
    }
  }

  private static func serverTargetLabel(for target: UserFacingError.ServerTarget) -> String {
    switch target {
    case .appView: return "AppView"
    case .chat: return "Chat"
    }
  }
}

// MARK: - ErrorStateView Support Report Integration

extension ErrorStateView {
  var isMLSRuntimeAllowed: Bool {
    appStateManager?.lifecycle.appState?.isMLSRuntimeAllowed ?? false
  }

  /// Whether this error state is eligible to offer a support report handoff.
  var isSupportReportEligible: Bool {
    if allowsSupportReport == false {
      return false
    }
    if let error, UserFacingError.kind(of: error) == .cancelled {
      return false
    }
    return true
  }

  /// Whether the current style should display the `Report a Problem` action.
  var showsSupportReportButton: Bool {
    guard isSupportReportEligible else { return false }
    switch style {
    case .fullScreen, .overlay:
      return true
    case .compact:
      return allowsSupportReport == true || actionMode == .none
    }
  }

  func makeSupportSheetRequest(id: UUID = UUID()) -> ErrorSupportSheetRequest {
    ErrorSupportSheetRequest.make(
      id: id,
      title: title,
      action: action,
      error: error,
      serverTarget: serverTarget,
      supportCategory: supportCategory
    )
  }

  @MainActor
  func presentSupportReport() {
    supportSheetRequest = makeSupportSheetRequest()
  }

  func supportReportButton(size: CatbirdButtonSize) -> some View {
    Button {
      presentSupportReport()
    } label: {
      Label(
        String(
          localized: "Report a Problem",
          comment: "Secondary action on error views to open the support report sheet."
        ),
        systemImage: "ladybug"
      )
    }
    .buttonStyle(.catbird(.quiet, size: size))
    .accessibilityHint(
      String(
        localized: "Opens a redacted diagnostic report you can review before sharing.",
        comment: "Accessibility hint for the Report a Problem button on error views."
      )
    )
  }
}
