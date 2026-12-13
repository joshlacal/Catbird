//
//  SupportDiagnosticsViewModel.swift
//  Catbird
//
//  Observable state and actions for the unified in-app support and diagnostic bundle sheet.
//

import Foundation
import Observation

@MainActor
@Observable
final class SupportDiagnosticsViewModel {
  enum CopyFeedback: Equatable, Sendable {
    case summaryCopied
    case bundleCopied

    var message: String {
      switch self {
      case .summaryCopied:
        return String(localized: "Device summary copied to clipboard.", comment: "Confirmation banner after copying the device diagnostic summary.")
      case .bundleCopied:
        return String(localized: "Diagnostic bundle copied to clipboard.", comment: "Confirmation banner after copying the full diagnostic bundle.")
      }
    }
  }

  // MARK: - State

  var category: DiagnosticProblemCategory
  var userNotes: String = ""
  var includeAppLogs: Bool = true
  var includeMLSDiagnostics: Bool
  var logTimeRange: LogTimeRange = .lastHour

  private(set) var environment: DiagnosticEnvironmentMetadata
  private(set) var bundle: DiagnosticBundle?
  private(set) var isBuilding = false
  private(set) var copyFeedback: CopyFeedback?

  private let builder: DiagnosticsBundleBuilder
  private let tempFileStore: SensitiveTempFileStore
  private let supportURLProvider: () -> URL?
  private let supportEmailProvider: () -> String?
  private var buildTask: Task<Void, Never>?
  private var feedbackTask: Task<Void, Never>?

  // MARK: - Initialization

  init(
    mlsRuntimeAllowed: Bool,
    initialCategory: DiagnosticProblemCategory = .general,
    defaultIncludeMLSDiagnostics: Bool = false,
    environment: DiagnosticEnvironmentMetadata? = nil,
    builder: DiagnosticsBundleBuilder = DiagnosticsBundleBuilder(),
    tempFileStore: SensitiveTempFileStore = .shared,
    supportURLProvider: @escaping () -> URL? = { LegalConfig.supportURL },
    supportEmailProvider: @escaping () -> String? = { LegalConfig.supportEmail }
  ) {
    self.environment = environment ?? DiagnosticEnvironmentMetadata.current(mlsRuntimeAllowed: mlsRuntimeAllowed)
    self.category = initialCategory
    self.includeMLSDiagnostics = mlsRuntimeAllowed && defaultIncludeMLSDiagnostics
    self.builder = builder
    self.tempFileStore = tempFileStore
    self.supportURLProvider = supportURLProvider
    self.supportEmailProvider = supportEmailProvider
  }

  // MARK: - Derived Properties

  var isMLSRuntimeAllowed: Bool {
    environment.mlsRuntimeAllowed
  }

  var summaryText: String {
    bundle?.summaryText ?? [
      "Category: \(category.exportLabel)",
      environment.formattedSummary,
    ].joined(separator: "\n")
  }

  var supportWebURL: URL? {
    supportURLProvider()
  }

  var supportMailtoURL: URL? {
    guard let email = supportEmailProvider() else { return nil }
    var components = URLComponents()
    components.scheme = "mailto"
    components.path = email
    components.queryItems = [
      URLQueryItem(name: "subject", value: "Catbird Support — \(category.exportLabel)"),
      URLQueryItem(name: "body", value: "\(summaryText)\n\nDescribe what happened:\n"),
    ]
    return components.url ?? URL(string: "mailto:\(email)")
  }

  var primarySupportURL: URL? {
    supportWebURL ?? supportMailtoURL
  }

  // MARK: - Actions

  func rebuildBundle() {
    buildTask?.cancel()
    isBuilding = true

    let request = DiagnosticBundleRequest(
      environment: environment,
      category: category,
      userNotes: userNotes,
      includeAppLogs: includeAppLogs,
      includeMLSDiagnostics: environment.mlsRuntimeAllowed && includeMLSDiagnostics,
      logTimeRange: logTimeRange
    )
    let builder = self.builder

    buildTask = Task { [weak self] in
      let built = await builder.buildBundle(for: request)
      guard !Task.isCancelled else { return }
      guard let self else { return }
      self.bundle = built
      self.isBuilding = false
    }
  }

  func copySummaryToClipboard() {
    PlatformApplication.copyToClipboard(summaryText)
    showCopyFeedback(.summaryCopied)
  }

  func copyFullBundleToClipboard() {
    let text = bundle?.fullText ?? summaryText
    PlatformApplication.copyToClipboard(text)
    showCopyFeedback(.bundleCopied)
  }

  func cancelPendingTasks() {
    buildTask?.cancel()
    feedbackTask?.cancel()
  }

  func cleanupExportedFiles() {
    tempFileStore.purgeDiagnosticBundles()
  }

  // MARK: - Private Helpers

  private func showCopyFeedback(_ feedback: CopyFeedback) {
    copyFeedback = feedback
    feedbackTask?.cancel()
    feedbackTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(2.5))
      guard !Task.isCancelled else { return }
      self?.copyFeedback = nil
    }
  }
}
