//
//  DiagnosticsBundleBuilder.swift
//  Catbird
//
//  Assembles redacted on-device diagnostic bundles off the main actor under Swift 6
//  strict concurrency, including device/environment metadata, OSLog entries, and
//  optional encrypted chat (MLS) diagnostics.
//

import CatbirdMLSCore
import CoreTransferable
import Foundation
import UniformTypeIdentifiers

// MARK: - Problem Category

enum DiagnosticProblemCategory: String, CaseIterable, Identifiable, Sendable {
  case general
  case feed
  case sync
  case encryptedChat
  case notifications
  case account
  case other

  var id: String { rawValue }

  var title: String {
    switch self {
    case .general:
      return String(localized: "General Issue", comment: "Support report problem category.")
    case .feed:
      return String(localized: "Feeds & Timeline", comment: "Support report problem category.")
    case .sync:
      return String(localized: "Sync & Loading", comment: "Support report problem category.")
    case .encryptedChat:
      return String(localized: "Encrypted Chat", comment: "Support report problem category.")
    case .notifications:
      return String(localized: "Notifications", comment: "Support report problem category.")
    case .account:
      return String(localized: "Account & Sign In", comment: "Support report problem category.")
    case .other:
      return String(localized: "Other", comment: "Support report problem category.")
    }
  }

  var systemImage: String {
    switch self {
    case .general: return "wrench.and.screwdriver"
    case .feed: return "newspaper"
    case .sync: return "arrow.triangle.2.circlepath"
    case .encryptedChat: return "lock.shield"
    case .notifications: return "bell"
    case .account: return "person.crop.circle"
    case .other: return "ellipsis.circle"
    }
  }

  /// Stable English label written into the diagnostic file header for support triage.
  var exportLabel: String {
    switch self {
    case .general: return "General Issue"
    case .feed: return "Feeds & Timeline"
    case .sync: return "Sync & Loading"
    case .encryptedChat: return "Encrypted Chat"
    case .notifications: return "Notifications"
    case .account: return "Account & Sign In"
    case .other: return "Other"
    }
  }
}

// MARK: - Environment Metadata

struct DiagnosticEnvironmentMetadata: Sendable, Equatable {
  let appVersion: String
  let osVersion: String
  let deviceModel: String
  let platform: String
  let mlsRuntimeAllowed: Bool
  let generatedAt: Date

  init(
    appVersion: String,
    osVersion: String,
    deviceModel: String,
    platform: String,
    mlsRuntimeAllowed: Bool,
    generatedAt: Date = Date()
  ) {
    self.appVersion = appVersion
    self.osVersion = osVersion
    self.deviceModel = deviceModel
    self.platform = platform
    self.mlsRuntimeAllowed = mlsRuntimeAllowed
    self.generatedAt = generatedAt
  }

  @MainActor
  static func current(
    mlsRuntimeAllowed: Bool,
    bundle: Bundle = .main,
    generatedAt: Date = Date()
  ) -> DiagnosticEnvironmentMetadata {
    let platformName: String
    #if os(iOS)
    platformName = "iOS"
    #elseif os(macOS)
    platformName = "macOS"
    #else
    platformName = "Apple"
    #endif

    return DiagnosticEnvironmentMetadata(
      appVersion: bundle.appVersionString,
      osVersion: PlatformDeviceInfo.systemVersion,
      deviceModel: PlatformDeviceInfo.deviceModel,
      platform: platformName,
      mlsRuntimeAllowed: mlsRuntimeAllowed,
      generatedAt: generatedAt
    )
  }

  var mlsStatusLabel: String {
    mlsRuntimeAllowed ? "Enabled" : "Disabled"
  }

  var formattedSummary: String {
    let timestamp = Self.iso8601String(from: generatedAt)
    return [
      "App Version: \(appVersion)",
      "Platform: \(platform)",
      "OS Version: \(osVersion)",
      "Device Model: \(deviceModel)",
      "MLS Runtime: \(mlsStatusLabel)",
      "Generated: \(timestamp)",
    ].joined(separator: "\n")
  }

  static func iso8601String(from date: Date) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.string(from: date)
  }
}

// MARK: - Bundle Request, Result, and Transferable File

struct DiagnosticBundleRequest: Sendable, Equatable {
  let environment: DiagnosticEnvironmentMetadata
  let category: DiagnosticProblemCategory
  let userNotes: String
  let includeAppLogs: Bool
  let includeMLSDiagnostics: Bool
  let logTimeRange: LogTimeRange

  init(
    environment: DiagnosticEnvironmentMetadata,
    category: DiagnosticProblemCategory = .general,
    userNotes: String = "",
    includeAppLogs: Bool = true,
    includeMLSDiagnostics: Bool = false,
    logTimeRange: LogTimeRange = .lastHour
  ) {
    self.environment = environment
    self.category = category
    self.userNotes = userNotes
    self.includeAppLogs = includeAppLogs
    self.includeMLSDiagnostics = includeMLSDiagnostics
    self.logTimeRange = logTimeRange
  }
}

struct DiagnosticBundle: Sendable, Equatable {
  let summaryText: String
  let fullText: String
  let appLogLineCount: Int
  let includedMLSDiagnostics: Bool
  let generatedAt: Date
  let suggestedFilename: String

  var file: DiagnosticBundleFile {
    DiagnosticBundleFile(filename: suggestedFilename, content: fullText)
  }
}

struct DiagnosticBundleFile: Transferable, Sendable, Equatable {
  let filename: String
  let content: String

  /// Writes the bundle content through `SensitiveTempFileStore` so exported files receive
  /// `FileProtectionType.complete` (iOS), `0o600` permissions, and backup exclusion.
  func writeProtectedFile(
    using store: SensitiveTempFileStore = .shared
  ) throws -> URL {
    let prefix = Self.sanitizedFilenamePrefix(from: filename)
    return try store.writeProtectedData(
      Data(content.utf8),
      prefix: prefix,
      fileExtension: "txt"
    )
  }

  private static func sanitizedFilenamePrefix(from filename: String) -> String {
    let baseName = URL(fileURLWithPath: filename).lastPathComponent
    let withoutExtension: String
    if baseName.lowercased().hasSuffix(".txt") {
      withoutExtension = String(baseName.dropLast(4))
    } else {
      withoutExtension = baseName
    }
    let trimmed = withoutExtension.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      return SensitiveTempFileStore.diagnosticBundlePrefix.trimmingCharacters(
        in: CharacterSet(charactersIn: "-")
      )
    }
    if trimmed.hasPrefix(SensitiveTempFileStore.diagnosticBundlePrefix) {
      return trimmed
    }
    return "\(SensitiveTempFileStore.diagnosticBundlePrefix)\(trimmed)"
  }

  static var transferRepresentation: some TransferRepresentation {
    FileRepresentation(exportedContentType: .plainText) { file in
      let url = try file.writeProtectedFile()
      return SentTransferredFile(url)
    }
  }
}

// MARK: - Redactor

/// Strips AT Protocol DIDs, email addresses, Bluesky handles, authorization headers,
/// OAuth/DPoP tokens, JWTs, session cookies, and private message bodies from diagnostic text.
enum DiagnosticBundleRedactor: Sendable {
  private struct RedactionRule: Sendable {
    let regex: NSRegularExpression
    let replacement: String
  }

  private static let rules: [RedactionRule] = {
    let patterns: [(String, String)] = [
      // HTTP Authorization / DPoP headers (including Bearer, DPoP, Basic, or arbitrary schemes)
      (
        #"(?i)\b(authorization\s*[:=]\s*)(?:bearer|dpop|basic)\s+[A-Za-z0-9._~+/=-]+"#,
        "$1[REDACTED]"
      ),
      (
        #"(?i)\b(authorization\s*[:=]\s*)[^\r\n,;]+"#,
        "$1[REDACTED]"
      ),
      (
        #"(?i)\b(dpop\s*[:=]\s*)[A-Za-z0-9._~+/=-]+"#,
        "$1[REDACTED]"
      ),
      // Standalone Bearer / DPoP tokens
      (
        #"(?i)\b(bearer|dpop)\s+[A-Za-z0-9._~+/=-]{8,}"#,
        "$1 [REDACTED]"
      ),
      // Cookie / Set-Cookie headers
      (
        #"(?i)\b((?:set-)?cookie\s*[:=]\s*)[^\r\n]+"#,
        "$1[REDACTED]"
      ),
      // JSON or key-value OAuth / session tokens and secrets
      (
        #"(?i)("?(?:access_token|refresh_token|accessJwt|refreshJwt|id_token|dpop_nonce|dpop_proof|client_secret|code_verifier|app_password|password|session_token|session_id|sid|api_key|apikey|token)"?\s*[:=]\s*)"[^"]*""#,
        #"$1"[REDACTED]""#
      ),
      (
        #"(?i)\b((?:access_token|refresh_token|accessJwt|refreshJwt|id_token|dpop_nonce|dpop_proof|client_secret|code_verifier|app_password|password|session_token|session_id|sid|api_key|apikey|token)\s*[:=]\s*)[^\s,&;}\]]+"#,
        "$1[REDACTED]"
      ),
      // Private message body fields in structured logs or JSON payloads
      (
        #"(?i)("?(?:plaintext|messageBody|message_body|decryptedText|decrypted_text|privateMessage|private_message)"?\s*[:=]\s*)"[^"]*""#,
        #"$1"[REDACTED]""#
      ),
      (
        #"(?i)\b((?:plaintext|messageBody|message_body|decryptedText|decrypted_text|privateMessage|private_message)\s*[:=]\s*)[^\r\n,&;}\]]+"#,
        "$1[REDACTED]"
      ),
      // Compact JWTs (header.payload.signature)
      (
        #"\beyJ[A-Za-z0-9_-]{4,}\.[A-Za-z0-9_-]{4,}\.[A-Za-z0-9_-]{4,}\b"#,
        "[REDACTED_JWT]"
      ),
      // Email addresses (must run before @-prefixed handle rules)
      (
        #"(?i)\b[A-Z0-9._%+-]+@[A-Z0-9-]+(?:\.[A-Z0-9-]+)+\b"#,
        "[REDACTED_EMAIL]"
      ),
      // Structured handle fields in JSON or key-value logs
      (
        #"(?i)("?(?:handle|user_handle|userHandle|actor_handle|actorHandle)"?\s*[:=]\s*)"[^"]*""#,
        #"$1"[REDACTED_HANDLE]""#
      ),
      (
        #"(?i)\b((?:handle|user_handle|userHandle|actor_handle|actorHandle)\s*[:=]\s*)@?[A-Z0-9](?:[A-Z0-9-]*[A-Z0-9])?(?:\.[A-Z0-9](?:[A-Z0-9-]*[A-Z0-9])?)+\b"#,
        "$1[REDACTED_HANDLE]"
      ),
      // @-prefixed domain handles
      (
        #"(?i)(?<![A-Z0-9._%+-])@[A-Z0-9](?:[A-Z0-9-]*[A-Z0-9])?(?:\.[A-Z0-9](?:[A-Z0-9-]*[A-Z0-9])?)+\b"#,
        "[REDACTED_HANDLE]"
      ),
      // Bare *.bsky.social handles (preserving XRPC host URLs)
      (
        #"(?i)(?<![A-Z0-9._-])(?:[A-Z0-9](?:[A-Z0-9-]*[A-Z0-9])?\.)+bsky\.social\b(?!/xrpc\b)"#,
        "[REDACTED_HANDLE]"
      )
    ]

    return patterns.compactMap { pattern, replacement in
      guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
        return nil
      }
      return RedactionRule(regex: regex, replacement: replacement)
    }
  }()

  /// Redacts account identifiers (via `SentryService.redactingAccountIdentifiers(_:)`)
  /// and strips sensitive credentials, cookies, and private message bodies.
  static func redact(_ text: String) -> String {
    guard !text.isEmpty else { return text }
    var sanitized = SentryService.redactingAccountIdentifiers(text)
    for rule in rules {
      let range = NSRange(sanitized.startIndex..., in: sanitized)
      sanitized = rule.regex.stringByReplacingMatches(
        in: sanitized,
        options: [],
        range: range,
        withTemplate: rule.replacement
      )
    }
    return sanitized
  }
}

struct DiagnosticCollectedPayload: Sendable, Equatable {
  enum AppLogsResult: Sendable, Equatable {
    case omitted
    case collected([String])
    case failed(String)
  }

  enum MLSDiagnosticsResult: Sendable, Equatable {
    case omitted
    case collected(String?)
  }

  let appLogs: AppLogsResult
  let mlsDiagnostics: MLSDiagnosticsResult
}

// MARK: - Diagnostics Bundle Builder Actor

actor DiagnosticsBundleBuilder {
  typealias LogLinesProvider = @Sendable (LogTimeRange) async throws -> [String]
  typealias MLSDiagnosticsProvider = @Sendable () async -> String?

  private let logLinesProvider: LogLinesProvider
  private let mlsDiagnosticsProvider: MLSDiagnosticsProvider

  init(
    logLinesProvider: @escaping LogLinesProvider = { timeRange in
      try await SystemLogService.collectRecentLogLines(timeRange: timeRange, maxEntries: 400)
    },
    mlsDiagnosticsProvider: @escaping MLSDiagnosticsProvider = {
      let exported = MLSDiagnostics.exportText()
      return exported.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : exported
    }
  ) {
    self.logLinesProvider = logLinesProvider
    self.mlsDiagnosticsProvider = mlsDiagnosticsProvider
  }

  func collectPayload(
    includeAppLogs: Bool,
    logTimeRange: LogTimeRange,
    includeMLSDiagnostics: Bool,
    mlsRuntimeAllowed: Bool
  ) async -> DiagnosticCollectedPayload {
    let appLogs: DiagnosticCollectedPayload.AppLogsResult
    if includeAppLogs {
      do {
        let rawLines = try await logLinesProvider(logTimeRange)
        let redactedLines = rawLines.map { DiagnosticBundleRedactor.redact($0) }
        appLogs = .collected(redactedLines)
      } catch {
        let safeError = DiagnosticBundleRedactor.redact(error.localizedDescription)
        appLogs = .failed(safeError)
      }
    } else {
      appLogs = .omitted
    }

    let mlsDiagnostics: DiagnosticCollectedPayload.MLSDiagnosticsResult
    if mlsRuntimeAllowed && includeMLSDiagnostics {
      if let rawMLS = await mlsDiagnosticsProvider() {
        mlsDiagnostics = .collected(DiagnosticBundleRedactor.redact(rawMLS))
      } else {
        mlsDiagnostics = .collected(nil)
      }
    } else {
      mlsDiagnostics = .omitted
    }

    return DiagnosticCollectedPayload(appLogs: appLogs, mlsDiagnostics: mlsDiagnostics)
  }

  func buildBundle(for request: DiagnosticBundleRequest) async -> DiagnosticBundle {
    let payload = await collectPayload(
      includeAppLogs: request.includeAppLogs,
      logTimeRange: request.logTimeRange,
      includeMLSDiagnostics: request.includeMLSDiagnostics,
      mlsRuntimeAllowed: request.environment.mlsRuntimeAllowed
    )
    return Self.formatBundle(for: request, payload: payload)
  }

  nonisolated static func formatBundle(
    for request: DiagnosticBundleRequest,
    payload: DiagnosticCollectedPayload
  ) -> DiagnosticBundle {
    let summary = buildSummaryText(for: request)
    var sections: [String] = [
      "=== Catbird Diagnostic Bundle ===",
      summary,
    ]

    let trimmedNotes = request.userNotes.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmedNotes.isEmpty {
      sections.append(
        [
          "=== Problem Details ===",
          DiagnosticBundleRedactor.redact(trimmedNotes),
        ].joined(separator: "\n")
      )
    }

    var appLogLineCount = 0
    switch payload.appLogs {
    case .omitted:
      break
    case .collected(let redactedLines):
      appLogLineCount = redactedLines.count
      let logBody = redactedLines.isEmpty
        ? "No recent app log entries were recorded for the selected time window."
        : redactedLines.joined(separator: "\n")
      sections.append(
        [
          "=== Recent App Logs (\(redactedLines.count) lines) ===",
          logBody
        ].joined(separator: "\n")
      )
    case .failed(let safeError):
      sections.append(
        [
          "=== Recent App Logs ===",
          "Unable to read OSLogStore entries: \(safeError)"
        ].joined(separator: "\n")
      )
    }

    var includedMLS = false
    if request.environment.mlsRuntimeAllowed {
      switch payload.mlsDiagnostics {
      case .omitted:
        break
      case .collected(let redactedMLS):
        includedMLS = true
        if let redactedMLS {
          sections.append(
            [
              "=== Encrypted Chat Diagnostics ===",
              redactedMLS
            ].joined(separator: "\n")
          )
        } else {
          sections.append(
            [
              "=== Encrypted Chat Diagnostics ===",
              "No encrypted chat diagnostic events recorded on this device."
            ].joined(separator: "\n")
          )
        }
      }
    }

    let fullText = sections.joined(separator: "\n\n")
    let filename = makeFilename(for: request.environment.generatedAt)

    return DiagnosticBundle(
      summaryText: summary,
      fullText: fullText,
      appLogLineCount: appLogLineCount,
      includedMLSDiagnostics: includedMLS,
      generatedAt: request.environment.generatedAt,
      suggestedFilename: filename
    )
  }

  nonisolated static func buildSummaryText(for request: DiagnosticBundleRequest) -> String {
    var lines = [
      "Category: \(request.category.exportLabel)",
      request.environment.formattedSummary
    ]
    let trimmedNotes = request.userNotes.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmedNotes.isEmpty {
      lines.append("Notes: \(DiagnosticBundleRedactor.redact(trimmedNotes))")
    }
    return lines.joined(separator: "\n")
  }

  private nonisolated static func makeFilename(for date: Date) -> String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    return "catbird-diagnostics-\(formatter.string(from: date)).txt"
  }
}
