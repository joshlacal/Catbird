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

  private struct PayloadCacheKey: Equatable, Hashable, Sendable {
    let includeAppLogs: Bool
    let logTimeRange: LogTimeRange
    let includeMLSDiagnostics: Bool
  }

  // MARK: - State

  var category: DiagnosticProblemCategory
  var userNotes: String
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
  private let notesDebounceDuration: Duration
  private var cachedPayloadKey: PayloadCacheKey?
  private var cachedPayload: DiagnosticCollectedPayload?
  private var buildTask: Task<Void, Never>?
  private var notesDebounceTask: Task<Void, Never>?
  private var feedbackTask: Task<Void, Never>?

  // MARK: - Initialization

  init(
    mlsRuntimeAllowed: Bool,
    initialCategory: DiagnosticProblemCategory = .general,
    defaultIncludeMLSDiagnostics: Bool = false,
    initialNotes: String = "",
    environment: DiagnosticEnvironmentMetadata? = nil,
    builder: DiagnosticsBundleBuilder = DiagnosticsBundleBuilder(),
    tempFileStore: SensitiveTempFileStore = .shared,
    supportURLProvider: @escaping () -> URL? = { LegalConfig.supportURL },
    supportEmailProvider: @escaping () -> String? = { LegalConfig.supportEmail },
    notesDebounceDuration: Duration = .milliseconds(250)
  ) {
    self.environment = environment ?? DiagnosticEnvironmentMetadata.current(mlsRuntimeAllowed: mlsRuntimeAllowed)
    self.category = initialCategory
    self.userNotes = DiagnosticBundleRedactor.redact(initialNotes)
    self.includeMLSDiagnostics = mlsRuntimeAllowed && defaultIncludeMLSDiagnostics
    self.builder = builder
    self.tempFileStore = tempFileStore
    self.supportURLProvider = supportURLProvider
    self.supportEmailProvider = supportEmailProvider
    self.notesDebounceDuration = notesDebounceDuration
  }

  // MARK: - Derived Properties

  var isMLSRuntimeAllowed: Bool {
    environment.mlsRuntimeAllowed
  }

  var summaryText: String {
    DiagnosticsBundleBuilder.buildSummaryText(for: makeBundleRequest())
  }

  var supportWebURL: URL? {
    supportURLProvider()
  }

  /// Support web URL enriched with safe, redacted device/category metadata query parameters.
  /// Never includes raw logs, handles, DIDs, tokens, or free-form user notes.
  var supportHandoffURL: URL? {
    guard let baseURL = supportWebURL else { return nil }
    guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
      return baseURL
    }
    let metadataItems: [URLQueryItem] = [
      URLQueryItem(name: "category", value: DiagnosticBundleRedactor.redact(category.rawValue)),
      URLQueryItem(name: "app_version", value: DiagnosticBundleRedactor.redact(environment.appVersion)),
      URLQueryItem(name: "platform", value: DiagnosticBundleRedactor.redact(environment.platform)),
      URLQueryItem(name: "os_version", value: DiagnosticBundleRedactor.redact(environment.osVersion))
    ]
    let metadataKeys = Set(metadataItems.map(\.name))
    let existingItems = (components.queryItems ?? []).filter { !metadataKeys.contains($0.name) }
    components.queryItems = existingItems + metadataItems
    return components.url ?? baseURL
  }

  var supportMailtoURL: URL? {
    guard let email = supportEmailProvider() else { return nil }
    var components = URLComponents()
    components.scheme = "mailto"
    components.path = email
    let hasNotes = !userNotes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    let prompt = hasNotes ? "Additional details:" : "Describe what happened:"
    components.queryItems = [
      URLQueryItem(name: "subject", value: "Catbird Support — \(category.exportLabel)"),
      URLQueryItem(name: "body", value: "\(summaryText)\n\n\(prompt)\n")
    ]
    return components.url ?? URL(string: "mailto:\(email)")
  }

  var primarySupportURL: URL? {
    supportWebURL ?? supportMailtoURL
  }

  // MARK: - Actions

  func rebuildBundle() {
    notesDebounceTask?.cancel()
    notesDebounceTask = nil

    let cacheKey = currentPayloadCacheKey
    if cachedPayloadKey == cacheKey, let payload = cachedPayload {
      buildTask?.cancel()
      buildTask = nil
      bundle = DiagnosticsBundleBuilder.formatBundle(for: makeBundleRequest(), payload: payload)
      isBuilding = false
      return
    }

    buildTask?.cancel()
    isBuilding = true

    let request = makeBundleRequest()
    let builder = self.builder

    buildTask = Task { [weak self] in
      let payload = await builder.collectPayload(
        includeAppLogs: request.includeAppLogs,
        logTimeRange: request.logTimeRange,
        includeMLSDiagnostics: request.includeMLSDiagnostics,
        mlsRuntimeAllowed: request.environment.mlsRuntimeAllowed
      )
      guard !Task.isCancelled else { return }
      guard let self else { return }
      self.cachedPayloadKey = cacheKey
      self.cachedPayload = payload
      self.bundle = DiagnosticsBundleBuilder.formatBundle(for: self.makeBundleRequest(), payload: payload)
      self.isBuilding = false
      self.buildTask = nil
    }
  }

  func scheduleNotesRebuild() {
    notesDebounceTask?.cancel()
    let delay = notesDebounceDuration
    notesDebounceTask = Task { [weak self] in
      if delay > .zero {
        try? await Task.sleep(for: delay)
      }
      guard !Task.isCancelled else { return }
      guard let self else { return }
      self.reformatCachedBundleIfAvailable()
      self.notesDebounceTask = nil
    }
  }

  func copySummaryToClipboard() {
    PlatformApplication.copyToClipboard(summaryText)
    showCopyFeedback(.summaryCopied)
  }

  func copyFullBundleToClipboard() {
    if cachedPayloadKey == currentPayloadCacheKey, let payload = cachedPayload {
      notesDebounceTask?.cancel()
      notesDebounceTask = nil
      bundle = DiagnosticsBundleBuilder.formatBundle(for: makeBundleRequest(), payload: payload)
    }
    let text = bundle?.fullText ?? summaryText
    PlatformApplication.copyToClipboard(text)
    showCopyFeedback(.bundleCopied)
  }

  func cancelPendingTasks() {
    buildTask?.cancel()
    buildTask = nil
    notesDebounceTask?.cancel()
    notesDebounceTask = nil
    feedbackTask?.cancel()
    feedbackTask = nil
  }

  func waitForPendingBuild() async {
    if let buildTask {
      await buildTask.value
    }
    if let notesDebounceTask {
      await notesDebounceTask.value
    }
  }

  func cleanupExportedFiles() {
    tempFileStore.purgeDiagnosticBundles()
  }

  // MARK: - Private Helpers

  private var currentPayloadCacheKey: PayloadCacheKey {
    PayloadCacheKey(
      includeAppLogs: includeAppLogs,
      logTimeRange: logTimeRange,
      includeMLSDiagnostics: environment.mlsRuntimeAllowed && includeMLSDiagnostics
    )
  }

  private func makeBundleRequest() -> DiagnosticBundleRequest {
    DiagnosticBundleRequest(
      environment: environment,
      category: category,
      userNotes: userNotes,
      includeAppLogs: includeAppLogs,
      includeMLSDiagnostics: environment.mlsRuntimeAllowed && includeMLSDiagnostics,
      logTimeRange: logTimeRange
    )
  }

  private func reformatCachedBundleIfAvailable() {
    let cacheKey = currentPayloadCacheKey
    if cachedPayloadKey == cacheKey, let payload = cachedPayload {
      bundle = DiagnosticsBundleBuilder.formatBundle(for: makeBundleRequest(), payload: payload)
      isBuilding = false
    } else if buildTask == nil {
      rebuildBundle()
    }
  }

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
