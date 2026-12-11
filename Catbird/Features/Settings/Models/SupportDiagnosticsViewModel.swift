import Foundation
import Observation

/// Observable view model driving `SupportReportSheet` and coordinating off-main-actor
/// diagnostic bundle generation via `DiagnosticsBundleBuilder`.
@Observable
@MainActor
final class SupportDiagnosticsViewModel {
  // MARK: - User Input

  var selectedCategory: SupportIssueCategory
  var userNotes: String = ""
  var includeSystemLogs: Bool = true
  var includeMLSDiagnostics: Bool
  var logTimeRange: LogTimeRange = .lastHour

  // MARK: - Output State

  let environmentInfo: DiagnosticsEnvironmentInfo
  private(set) var bundleFile: DiagnosticsBundleFile?
  private(set) var isBuilding: Bool = false
  private(set) var didCopySummary: Bool = false

  // MARK: - Dependencies

  private let builder: DiagnosticsBundleBuilder
  private let supportURLProvider: @Sendable () -> URL?
  private let supportEmailProvider: @Sendable () -> String?
  private var buildTask: Task<Void, Never>?
  private var copyFeedbackTask: Task<Void, Never>?

  // MARK: - Initialization

  init(
    environmentInfo: DiagnosticsEnvironmentInfo,
    initialCategory: SupportIssueCategory = .general,
    defaultIncludeMLSDiagnostics: Bool = false,
    builder: DiagnosticsBundleBuilder = DiagnosticsBundleBuilder(),
    supportURLProvider: @escaping @Sendable () -> URL? = { LegalConfig.supportURL },
    supportEmailProvider: @escaping @Sendable () -> String? = { LegalConfig.supportEmail }
  ) {
    self.environmentInfo = environmentInfo
    self.selectedCategory = initialCategory
    self.includeMLSDiagnostics = environmentInfo.mlsRuntimeAllowed && defaultIncludeMLSDiagnostics
    self.builder = builder
    self.supportURLProvider = supportURLProvider
    self.supportEmailProvider = supportEmailProvider
  }

  convenience init(
    mlsRuntimeAllowed: Bool,
    initialCategory: SupportIssueCategory = .general,
    defaultIncludeMLSDiagnostics: Bool = false,
    builder: DiagnosticsBundleBuilder = DiagnosticsBundleBuilder()
  ) {
    self.init(
      environmentInfo: .current(mlsRuntimeAllowed: mlsRuntimeAllowed),
      initialCategory: initialCategory,
      defaultIncludeMLSDiagnostics: defaultIncludeMLSDiagnostics,
      builder: builder
    )
  }

  // MARK: - Derived Properties

  var canIncludeMLSDiagnostics: Bool {
    environmentInfo.mlsRuntimeAllowed
  }

  var currentOptions: DiagnosticsBundleOptions {
    DiagnosticsBundleOptions(
      category: selectedCategory,
      userNotes: userNotes,
      includeSystemLogs: includeSystemLogs,
      includeMLSDiagnostics: canIncludeMLSDiagnostics && includeMLSDiagnostics,
      logTimeRange: logTimeRange
    )
  }

  var supportWebURL: URL? {
    supportURLProvider()
  }

  /// Builds a `mailto:` URL pre-populated with the issue category and redacted device summary
  /// when `LegalConfig.supportEmail` is configured.
  var supportMailtoURL: URL? {
    guard let email = supportEmailProvider() else { return nil }
    var components = URLComponents()
    components.scheme = "mailto"
    components.path = email
    let subject = "Catbird Support — \(selectedCategory.exportLabel) (\(environmentInfo.appVersion))"
    let body = """
    Please describe what happened above this line.

    ---
    \(redactedClipboardSummary)
    """
    components.queryItems = [
      URLQueryItem(name: "subject", value: subject),
      URLQueryItem(name: "body", value: body)
    ]
    return components.url
  }

  var redactedClipboardSummary: String {
    var lines = [
      "Catbird Support Summary",
      "Category: \(selectedCategory.exportLabel)",
      environmentInfo.summaryText
    ]
    let trimmedNotes = userNotes.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmedNotes.isEmpty {
      lines.append("Notes: \(DiagnosticsRedactor.redact(trimmedNotes))")
    }
    return DiagnosticsRedactor.redact(lines.joined(separator: "\n"))
  }

  // MARK: - Actions

  /// Rebuilds the redacted diagnostic bundle off the main actor.
  func rebuildBundle() {
    buildTask?.cancel()
    let environment = environmentInfo
    let options = currentOptions
    let builder = self.builder
    isBuilding = true

    buildTask = Task { [weak self] in
      let built = await builder.buildBundle(environment: environment, options: options)
      guard !Task.isCancelled else { return }
      self?.bundleFile = built
      self?.isBuilding = false
    }
  }

  /// Copies the redacted device and issue summary to the system clipboard on iOS and macOS.
  func copySummary() {
    PlatformApplication.copyToClipboard(redactedClipboardSummary)
    didCopySummary = true
    copyFeedbackTask?.cancel()
    copyFeedbackTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(2))
      guard !Task.isCancelled else { return }
      self?.didCopySummary = false
    }
  }

  func cancelPendingWork() {
    buildTask?.cancel()
    copyFeedbackTask?.cancel()
  }
}
