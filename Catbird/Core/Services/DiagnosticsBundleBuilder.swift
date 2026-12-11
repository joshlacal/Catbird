import CatbirdMLSCore
import CoreTransferable
import Foundation
import OSLog
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#endif

// MARK: - Diagnostics Redactor

/// Pure, thread-safe redaction pipeline applied to all diagnostic logs and support bundles
/// before display or export.
enum DiagnosticsRedactor: Sendable {
  /// Matches HTTP Authorization header values (e.g. `Authorization: Bearer ...`, `Authorization: DPoP ...`).
  private static let authorizationHeaderPattern = try? NSRegularExpression(
    pattern: #"(?i)\b(authorization|proxy-authorization)\s*[:=]\s*(?:bearer|dpop|basic|token)?\s*[^\s,;\"'\]\}]+"#
  )

  /// Matches standalone Bearer or DPoP token prefixes (e.g. `Bearer eyJ...`, `DPoP eyJ...`).
  private static let bearerOrDPoPTokenPattern = try? NSRegularExpression(
    pattern: #"(?i)\b(bearer|dpop)\s+[A-Za-z0-9\-._~+/]+=*"#
  )

  /// Matches Cookie and Set-Cookie headers.
  private static let cookieHeaderPattern = try? NSRegularExpression(
    pattern: #"(?i)\b(set-cookie|cookie)\s*[:=]\s*[^\r\n]+"#
  )

  /// Matches compact JWS/JWT tokens (`header.payload.signature`) commonly used for OAuth access/refresh tokens and DPoP proofs.
  private static let jwtPattern = try? NSRegularExpression(
    pattern: #"\beyJ[A-Za-z0-9_-]{6,}\.[A-Za-z0-9_-]{6,}\.[A-Za-z0-9_-]*\b"#
  )

  /// Matches sensitive credential or session key-value pairs in JSON, URL query strings, or log lines.
  private static let sensitiveKeyValuePattern = try? NSRegularExpression(
    pattern: #"(?i)("?(?:access_token|refresh_token|id_token|accessJwt|refreshJwt|dpop_proof|dpop|session_token|sessionId|session_id|session|password|app_password|client_secret|recovery_code|private_key|secret)"?\s*[:=]\s*)("[^"]*"|'[^']*'|[^\s,&;\]\}]+)"#
  )

  /// Matches private message body fields in structured or key-value log output.
  private static let privateMessageBodyPattern = try? NSRegularExpression(
    pattern: #"(?i)("?(?:plaintext|messageBody|message_body|decryptedText|decrypted_text|messageText|message_text|dmText|dm_text)"?\s*[:=]\s*)("[^"]*"|'[^']*'|[^\r\n,;\]\}]+)"#
  )

  /// Redacts AT Protocol DIDs, OAuth/DPoP tokens, authorization headers, session cookies,
  /// and private message bodies from `text`.
  static func redact(_ text: String) -> String {
    guard !text.isEmpty else { return text }

    var result = SentryService.redactingAccountIdentifiers(text)
    result = replacing(authorizationHeaderPattern, in: result, with: "$1: [REDACTED]")
    result = replacing(cookieHeaderPattern, in: result, with: "$1: [REDACTED]")
    result = replacing(bearerOrDPoPTokenPattern, in: result, with: "$1 [REDACTED]")
    result = replacing(jwtPattern, in: result, with: "[REDACTED_JWT]")
    result = replacing(sensitiveKeyValuePattern, in: result, with: "$1[REDACTED]")
    result = replacing(privateMessageBodyPattern, in: result, with: "$1[REDACTED_MESSAGE]")
    return result
  }

  private static func replacing(
    _ regex: NSRegularExpression?,
    in text: String,
    with template: String
  ) -> String {
    guard let regex else { return text }
    let range = NSRange(text.startIndex..., in: text)
    return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: template)
  }
}

// MARK: - Environment Metadata

/// Redacted device and app environment metadata included at the top of every diagnostic bundle.
struct DiagnosticsEnvironmentInfo: Sendable, Equatable {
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

  /// Concise multi-line summary suitable for display in the support sheet and clipboard copy.
  var summaryText: String {
    """
    App Version: \(appVersion)
    Platform: \(platform)
    OS Version: \(osVersion)
    Device Model: \(deviceModel)
    Encrypted Chat (MLS): \(mlsRuntimeAllowed ? "Enabled" : "Disabled")
    """
  }

  /// Structured header block placed at the start of every exported diagnostic bundle.
  var headerText: String {
    let timestamp = Self.formatISO8601(generatedAt)
    return """
    === Catbird Diagnostic Bundle ===
    Generated (UTC): \(timestamp)
    \(summaryText)
    Redaction: Account DIDs, tokens, authorization headers, cookies, and message bodies redacted
    """
  }

  @MainActor
  static func current(mlsRuntimeAllowed: Bool, generatedAt: Date = Date()) -> DiagnosticsEnvironmentInfo {
    let osVersion = ProcessInfo.processInfo.operatingSystemVersionString
    let deviceModel = hardwareModelIdentifier()
    let platform = currentPlatformName()
    return DiagnosticsEnvironmentInfo(
      appVersion: Bundle.main.appVersionString,
      osVersion: osVersion,
      deviceModel: deviceModel,
      platform: platform,
      mlsRuntimeAllowed: mlsRuntimeAllowed,
      generatedAt: generatedAt
    )
  }

  @MainActor
  private static func currentPlatformName() -> String {
    #if os(iOS)
    switch UIDevice.current.userInterfaceIdiom {
    case .pad:
      return "iPadOS"
    case .vision:
      return "visionOS"
    case .mac:
      return "Mac Catalyst"
    default:
      return "iOS"
    }
    #elseif os(macOS)
    return "macOS"
    #else
    return "Apple OS"
    #endif
  }

  private static func hardwareModelIdentifier() -> String {
    var systemInfo = utsname()
    uname(&systemInfo)
    let identifier = withUnsafePointer(to: &systemInfo.machine) {
      $0.withMemoryRebound(to: CChar.self, capacity: 1) {
        String(validatingCString: $0)
      }
    }
    if let identifier, !identifier.isEmpty {
      return identifier
    }
    return "Unknown"
  }

  private static func formatISO8601(_ date: Date) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    return formatter.string(from: date)
  }
}

// MARK: - Support Categories & Bundle Options

/// Issue category selected by the user in `SupportReportSheet`.
enum SupportIssueCategory: String, CaseIterable, Identifiable, Sendable {
  case general
  case feedAndSync
  case encryptedChat
  case notifications
  case accountAndAuth
  case performanceAndCrash

  var id: String { rawValue }

  var title: String {
    switch self {
    case .general:
      return String(localized: "General Issue", comment: "Support report issue category.")
    case .feedAndSync:
      return String(localized: "Feed & Sync", comment: "Support report issue category.")
    case .encryptedChat:
      return String(localized: "Encrypted Chat", comment: "Support report issue category.")
    case .notifications:
      return String(localized: "Notifications", comment: "Support report issue category.")
    case .accountAndAuth:
      return String(localized: "Account & Sign-In", comment: "Support report issue category.")
    case .performanceAndCrash:
      return String(localized: "Crash or Performance", comment: "Support report issue category.")
    }
  }

  /// Non-localized identifier written into exported diagnostic bundles.
  var exportLabel: String {
    switch self {
    case .general: return "General Issue"
    case .feedAndSync: return "Feed & Sync"
    case .encryptedChat: return "Encrypted Chat"
    case .notifications: return "Notifications"
    case .accountAndAuth: return "Account & Sign-In"
    case .performanceAndCrash: return "Crash or Performance"
    }
  }
}

/// Configuration controlling which diagnostic sections are assembled into a bundle.
struct DiagnosticsBundleOptions: Sendable, Equatable {
  var category: SupportIssueCategory
  var userNotes: String
  var includeSystemLogs: Bool
  var includeMLSDiagnostics: Bool
  var logTimeRange: LogTimeRange
  var maxLogEntries: Int

  init(
    category: SupportIssueCategory = .general,
    userNotes: String = "",
    includeSystemLogs: Bool = true,
    includeMLSDiagnostics: Bool = false,
    logTimeRange: LogTimeRange = .lastHour,
    maxLogEntries: Int = 500
  ) {
    self.category = category
    self.userNotes = userNotes
    self.includeSystemLogs = includeSystemLogs
    self.includeMLSDiagnostics = includeMLSDiagnostics
    self.logTimeRange = logTimeRange
    self.maxLogEntries = maxLogEntries
  }
}

// MARK: - Transferable Diagnostic Bundle File

/// Shareable plain-text `.txt` diagnostic bundle exported through `ShareLink`.
struct DiagnosticsBundleFile: Transferable, Sendable, Equatable {
  let filename: String
  let text: String
  let environmentSummary: String
  let systemLogLineCount: Int
  let includedMLSDiagnostics: Bool

  static var transferRepresentation: some TransferRepresentation {
    DataRepresentation(exportedContentType: .plainText) { file in
      Data(file.text.utf8)
    }
    .suggestedFileName { $0.filename }
  }
}

// MARK: - Diagnostics Bundle Builder Actor

/// Assembles redacted local diagnostic bundles off the main actor under Swift 6 strict concurrency.
actor DiagnosticsBundleBuilder {
  typealias LogLinesProvider = @Sendable (_ timeInterval: TimeInterval, _ maxEntries: Int) async throws -> [String]
  typealias MLSDiagnosticsProvider = @Sendable () -> String

  private let logLinesProvider: LogLinesProvider
  private let mlsDiagnosticsProvider: MLSDiagnosticsProvider

  init(
    logLinesProvider: @escaping LogLinesProvider = { timeInterval, maxEntries in
      try await SystemLogService.fetchRecentLogLines(
        timeInterval: timeInterval,
        maxEntries: maxEntries
      )
    },
    mlsDiagnosticsProvider: @escaping MLSDiagnosticsProvider = {
      MLSDiagnostics.exportText()
    }
  ) {
    self.logLinesProvider = logLinesProvider
    self.mlsDiagnosticsProvider = mlsDiagnosticsProvider
  }

  /// Builds a redacted diagnostic bundle containing environment metadata, optional OSLogStore logs,
  /// and optional MLS chat diagnostics.
  func buildBundle(
    environment: DiagnosticsEnvironmentInfo,
    options: DiagnosticsBundleOptions
  ) async -> DiagnosticsBundleFile {
    var sections: [String] = []
    sections.append(environment.headerText)

    var reportSection = """
    === Report Details ===
    Category: \(options.category.exportLabel)
    """
    let trimmedNotes = options.userNotes.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmedNotes.isEmpty {
      let redactedNotes = DiagnosticsRedactor.redact(trimmedNotes)
      reportSection += "\nNotes:\n\(redactedNotes)"
    }
    sections.append(reportSection)

    var logLineCount = 0
    if options.includeSystemLogs {
      do {
        let rawLines = try await logLinesProvider(
          options.logTimeRange.timeInterval,
          options.maxLogEntries
        )
        let redactedLines = rawLines.map { DiagnosticsRedactor.redact($0) }
        logLineCount = redactedLines.count
        if redactedLines.isEmpty {
          sections.append(
            """
            === System Logs (0 entries) ===
            No recent system log entries were found for the selected time window.
            """
          )
        } else {
          sections.append(
            """
            === System Logs (\(redactedLines.count) entries) ===
            \(redactedLines.joined(separator: "\n"))
            """
          )
        }
      } catch {
        let safeError = DiagnosticsRedactor.redact(error.localizedDescription)
        sections.append(
          """
          === System Logs (unavailable) ===
          Unable to read recent system logs: \(safeError)
          """
        )
      }
    }

    let shouldIncludeMLS = environment.mlsRuntimeAllowed && options.includeMLSDiagnostics
    if shouldIncludeMLS {
      let rawMLS = mlsDiagnosticsProvider().trimmingCharacters(in: .whitespacesAndNewlines)
      let redactedMLS = DiagnosticsRedactor.redact(rawMLS)
      if redactedMLS.isEmpty {
        sections.append(
          """
          === Encrypted Chat Diagnostics ===
          No recent encrypted chat diagnostic events recorded on this device.
          """
        )
      } else {
        sections.append(
          """
          === Encrypted Chat Diagnostics ===
          \(redactedMLS)
          """
        )
      }
    }

    // Defense-in-depth final redaction pass across the entire assembled document.
    let assembled = DiagnosticsRedactor.redact(sections.joined(separator: "\n\n")) + "\n"
    let filename = Self.makeFilename(for: environment.generatedAt)

    return DiagnosticsBundleFile(
      filename: filename,
      text: assembled,
      environmentSummary: DiagnosticsRedactor.redact(environment.summaryText),
      systemLogLineCount: logLineCount,
      includedMLSDiagnostics: shouldIncludeMLS
    )
  }

  private static func makeFilename(for date: Date) -> String {
    let formatter = DateFormatter()
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyyMMdd-HHmmss"
    return "catbird-diagnostics-\(formatter.string(from: date)).txt"
  }
}
